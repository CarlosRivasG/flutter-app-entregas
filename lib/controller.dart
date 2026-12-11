import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:uuid/uuid.dart';

import 'api.dart';
import 'store.dart';

abstract class SessionVault {
  Future<String?> read();
  Future<void> write(String value);
  Future<void> clear();
}

class SecureVault implements SessionVault {
  final FlutterSecureStorage storage = const FlutterSecureStorage();
  @override
  Future<String?> read() => storage.read(key: 'tachi_session');
  @override
  Future<void> write(String value) =>
      storage.write(key: 'tachi_session', value: value);
  @override
  Future<void> clear() => storage.delete(key: 'tachi_session');
}

class DriverController extends ChangeNotifier {
  final LocalStore store;
  final SessionVault vault;
  Map<String, dynamic>? session;
  List<Map<String, dynamic>> routes = [], outbox = [];
  bool ready = false,
      needsLogin = true,
      syncing = false,
      providerConfigured = false;
  String message = '';
  bool _disposed = false;
  DriverController(this.store, this.vault);
  String get owner => session?['driverId'] as String? ?? '';
  String get name => session?['name'] as String? ?? '';
  DriverApi get api => DriverApi(session!['baseUrl'] as String);
  String get token => session!['token'] as String;
  void changed() {
    if (!_disposed) notifyListeners();
  }

  Future<void> init() async {
    try {
      final saved = await vault.read();
      if (saved != null) {
        session = jsonDecode(saved);
        needsLogin = DateTime.parse(session!['expiresAt'])
            .isBefore(DateTime.now());
        await load();
      }
    } catch (_) {
      needsLogin = true;
      message =
          'No se pudo abrir la sesión. Ingresa nuevamente; no se borró SQLite.';
    }
    ready = true;
    changed();
    if (!needsLogin) unawaited(sync());
  }

  Future<void> login(String base, String code, String pin) async {
    final client = DriverApi(base);
    final value = await client.request(
      'login',
      body: {'loginCode': code.trim().toUpperCase(), 'pin': pin},
    );
    if (session != null &&
        (value['driverId'] != owner || client.baseUrl != session!['baseUrl']) &&
        (await store.pending(owner)).isNotEmpty) {
      try {
        await client.request('logout', token: value['token'], body: {});
      } catch (_) {}
      throw StateError(
        'Hay pendientes de otra cuenta o servidor. Vuelve a la cuenta original; no se cambiará su destino.',
      );
    }
    session = {...value, 'baseUrl': client.baseUrl};
    await vault.write(jsonEncode(session));
    needsLogin = false;
    await load();
    changed();
    await sync();
  }

  Future<void> load() async {
    if (owner.isEmpty) return;
    routes = await store.routes(owner);
    outbox = await store.pending(owner);
    for (final row in outbox) {
      if (row['kind'] != 'outcomes') continue;
      for (final r in routes.where((r) => r['id'] == row['route_id'])) {
        for (final s in r['shipments'] as List) {
          if (s['id'] == row['stop_id']) {
            final b = row['body'];
            s['delivery_status'] = b['status'];
            s['delivery_note'] = b['note'];
            s['receiver'] = b['receiver'];
            s['_pending'] = row['state'];
          }
        }
      }
    }
  }

  Map<String, dynamic>? route(String id) {
    for (final r in routes) {
      if (r['id'] == id) return r;
    }
    return null;
  }

  List<Map<String, dynamic>> stops(String id) {
    final r = route(id);
    if (r == null) return [];
    final list = (r['shipments'] as List).cast<Map<String, dynamic>>().toList();
    final order = (r['plan']?['shipmentIds'] as List?)?.cast<String>() ?? [];
    list.sort((a, b) {
      final x = order.indexOf(a['id']), y = order.indexOf(b['id']);
      return (x < 0 ? 10000 + (a['position'] as int) : x).compareTo(
        y < 0 ? 10000 + (b['position'] as int) : y,
      );
    });
    return list;
  }

  Future<void> sync() async {
    if (syncing || needsLogin || session == null) return;
    syncing = true;
    message = 'Sincronizando…';
    changed();
    try {
      for (final row in await store.pending(owner)) {
        if (row['state'] != 'pending') continue;
        try {
          await api.request(
            'routes/${row['route_id']}/${row['kind']}',
            token: token,
            body: Map<String, dynamic>.from(row['body']),
          );
          await store.remove(row['event_id']);
        } on ApiFailure catch (e) {
          if (e.status == 401) rethrow;
          if ([400, 409, 413].contains(e.status)) {
            await store.conflict(row['event_id'], e.data);
            continue;
          }
          rethrow;
        }
      }
      final list = await api.request('routes', token: token);
      providerConfigured = list['providerConfigured'] == true;
      final fetched = <Map<String, dynamic>>[];
      for (final r in list['routes'] as List) {
        fetched.add(await api.request('routes/${r['id']}', token: token));
      }
      await store.putRoutes(owner, fetched);
      message = 'Sincronización completa. No hay notificaciones push.';
    } on ApiFailure catch (e) {
      if (e.status == 401) needsLogin = true;
      message = e.toString();
    } catch (_) {
      message = 'Sin conexión o respuesta no disponible. Tus datos y pendientes siguen en este teléfono.';
    } finally {
      await load();
      syncing = false;
      changed();
    }
  }

  Future<void> saveOutcome(
    String routeId,
    Map<String, dynamic> stop,
    String status,
    String note,
    String receiver,
    Uint8List? photo,
  ) async {
    if (route(routeId)?['status'] != 'dispatched') {
      throw StateError('La ruta está cerrada.');
    }
    if (status != 'delivered' && status != 'failed') {
      throw ArgumentError('Resultado inválido.');
    }
    if (note.length > 2000 ||
        receiver.length > 120 ||
        (status == 'failed' && note.trim().isEmpty)) {
      throw ArgumentError('Revisa receptor y motivo (obligatorio al fallar).');
    }
    if (photo != null && (photo.isEmpty || photo.length > 1048576)) {
      throw ArgumentError('La foto debe ocupar entre 1 byte y 1 MB.');
    }
    final body = {
      'eventId': const Uuid().v4(),
      'shipmentId': stop['id'],
      'outcomeRevision': stop['outcome_revision'],
      'status': status,
      'note': note.trim(),
      'receiver': status == 'delivered' ? receiver.trim() : '',
      'occurredAt': DateTime.now().toUtc().toIso8601String(),
      if (photo != null) 'photoBase64': base64Encode(photo),
    };
    await store.enqueue(owner, routeId, 'outcomes', stop['id'], body);
    await load();
    message = 'Resultado guardado en el teléfono. Pendiente de confirmación del servidor.';
    changed();
    unawaited(sync());
  }

  Future<void> start(
    String id,
    double latitude,
    double longitude,
    String label,
    String mode,
    bool consent,
  ) async {
    if (!latitude.isFinite ||
        !longitude.isFinite ||
        latitude.abs() > 90 ||
        longitude.abs() > 180) {
      throw ArgumentError('Coordenadas fuera de rango.');
    }
    if (outbox.isNotEmpty) {
      throw StateError(
        'Sincroniza o resuelve los pendientes antes de calcular un inicio nuevo.',
      );
    }
    if (route(id)?['status'] != 'dispatched') {
      throw StateError('La ruta está cerrada.');
    }
    if (mode == 'road' && (!consent || !providerConfigured)) {
      throw StateError('Falta proveedor o autorización explícita.');
    }
    if (mode != 'manual' &&
        stops(id)
            .where((s) => s['delivery_status'] == 'pending')
            .any((s) => s['latitude'] == null || s['longitude'] == null)) {
      throw StateError(
        'Faltan ubicaciones. Puedes conservar el orden manual sin inventarlas.',
      );
    }
    final body = {
      'eventId': const Uuid().v4(),
      'version': route(id)!['version'],
      'latitude': latitude,
      'longitude': longitude,
      'label': label,
      'mode': mode,
      'consent': consent,
      'occurredAt': DateTime.now().toUtc().toIso8601String(),
    };
    await store.enqueue(owner, id, 'start-plan', '_start', body);
    await load();
    message = 'Inicio guardado en SQLite. El cálculo se confirma al sincronizar; no se inventa un recorrido offline.';
    changed();
    unawaited(sync());
  }

  Future<void> complete(String id) async {
    if (outbox.isNotEmpty) {
      throw StateError('Sincroniza o resuelve los pendientes antes de cerrar.');
    }
    if (stops(id).any((s) => s['delivery_status'] == 'pending')) {
      throw StateError('Aún hay pedidos pendientes.');
    }
    await store.enqueue(owner, id, 'complete', '_complete', {
      'eventId': const Uuid().v4(),
      'occurredAt': DateTime.now().toUtc().toIso8601String(),
    });
    await load();
    changed();
    unawaited(sync());
  }

  Future<void> discard(String eventId) async {
    await store.remove(eventId);
    await load();
    message = 'Pendiente local descartado por decisión del usuario. Se conserva el estado del servidor.';
    changed();
  }

  Future<void> retryReviewed(Map<String, dynamic> row) async {
    final current = row['failure']?['current'];
    if (row['kind'] != 'outcomes' ||
        current?['outcome_revision'] is! int ||
        row['failure']?['routeStatus'] != 'dispatched') {
      throw StateError(
        'No se puede reemplazar ese resultado. Revisa con el operador.',
      );
    }
    final body = Map<String, dynamic>.from(row['body']);
    body['eventId'] = const Uuid().v4();
    body['outcomeRevision'] = current['outcome_revision'];
    await store.replace(row['event_id'], body);
    await load();
    changed();
    unawaited(sync());
  }

  Future<void> logout() async {
    if (outbox.isNotEmpty) {
      throw StateError(
        'No se puede salir con pendientes. Sincroniza o resuelve los conflictos primero.',
      );
    }
    try {
      await api.request('logout', token: token, body: {});
    } catch (_) {}
    await store.putRoutes(owner, []);
    await vault.clear();
    session = null;
    routes = [];
    outbox = [];
    needsLogin = true;
    changed();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
