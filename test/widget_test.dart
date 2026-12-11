import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tachi_conductor/api.dart';
import 'package:tachi_conductor/controller.dart';
import 'package:tachi_conductor/main.dart';
import 'package:tachi_conductor/store.dart';

class MemoryVault implements SessionVault {
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String v) async {
    value = v;
  }

  @override
  Future<void> clear() async {
    value = null;
  }
}

Future<void> idle(DriverController c) async {
  for (var i = 0; i < 300 && c.syncing; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(c.syncing, false);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  sqfliteFfiInit();
  test(
    'SQLite persiste foto/UUID/ceros y no duplica pendientes de un pedido',
    () async {
      final dir = await Directory.systemTemp.createTemp('tachi-sqlite-');
      final file = '${dir.path}/test.db';
      var s = await LocalStore.open(factory: databaseFactoryFfi, file: file);
      await s.putRoutes('driver', [
        {'id': 'route', 'code': '000042'},
      ]);
      await s.enqueue('driver', 'route', 'outcomes', '1', {
        'eventId': 'fixed-uuid',
        'shipmentId': '1',
        'photoBase64': 'AQID',
        'outcomeRevision': 0,
      });
      await expectLater(
        s.enqueue('driver', 'route', 'outcomes', '1', {'eventId': 'another'}),
        throwsStateError,
      );
      await s.close();
      s = await LocalStore.open(factory: databaseFactoryFfi, file: file);
      expect((await s.routes('driver')).single['code'], '000042');
      expect((await s.pending('driver')).single['body']['photoBase64'], 'AQID');
      expect(await s.pending('other'), isEmpty);
      await s.close();
      await dir.delete(recursive: true);
    },
  );
  test('Offline → reinicio SQLite → sincronización y conflicto sin sobreescritura silenciosa', () async {
    final dir = await Directory.systemTemp.createTemp('tachi-offline-');
    final file = '${dir.path}/test.db';
    final vault = MemoryVault();
    var offline = true, revision = 0, status = 'pending', posts = 0;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final r = {
      'id': 'route',
      'name': 'Ruta ficticia',
      'version': 2,
      'date': '2026-11-29',
      'status': 'dispatched',
      'shipments': [
        {
          'id': '1',
          'code': '000042',
          'title': 'Caja ficticia',
          'address': 'Calle ficticia',
          'commune': 'Santiago',
          'position': 1,
          'delivery_status': 'pending',
          'outcome_revision': 0,
          'details': {},
        },
      ],
    };
    server.listen((q) async {
      if (offline) {
        (await q.response.detachSocket()).destroy();
        return;
      }
      q.response.headers.contentType = ContentType.json;
      Object value;
      if (q.uri.path.endsWith('/outcomes')) {
        final body = jsonDecode(await utf8.decoder.bind(q).join());
        posts++;
        if (body['outcomeRevision'] != revision) {
          q.response.statusCode = 409;
          value = {
            'message': 'Cambió el resultado',
            'routeStatus': 'dispatched',
            'current': {
              'outcome_revision': revision,
              'delivery_status': status,
            },
          };
        } else {
          revision++;
          status = body['status'];
          (r['shipments'] as List)[0]['outcome_revision'] = revision;
          (r['shipments'] as List)[0]['delivery_status'] = status;
          value = {'accepted': true};
        }
      } else if (q.uri.path.endsWith('/driver/routes')) {
        value = {
          'name': 'Ficticio',
          'routes': [
            {'id': 'route'},
          ],
          'providerConfigured': false,
        };
      } else {
        value = r;
      }
      q.response.write(jsonEncode(value));
      await q.response.close();
    });
    var s = await LocalStore.open(factory: databaseFactoryFfi, file: file);
    await s.putRoutes('driver', [r]);
    await vault.write(
      jsonEncode({
        'driverId': 'driver',
        'name': 'Ficticio',
        'token': 'a' * 64,
        'baseUrl': 'http://127.0.0.1:${server.port}/api',
        'expiresAt': DateTime.now()
            .add(const Duration(days: 1))
            .toIso8601String(),
      }),
    );
    var c = DriverController(s, vault);
    addTearDown(() async {
      c.dispose();
      await s.close();
      await server.close(force: true);
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    await c.init();
    await idle(c);
    await c.saveOutcome(
      'route',
      c.stops('route').first,
      'delivered',
      '',
      'Receptor ficticio',
      Uint8List.fromList([1, 2, 3]),
    );
    await idle(c);
    expect(c.outbox.length, 1);
    expect(c.stops('route').first['delivery_status'], 'delivered');
    expect(posts, 0);
    await expectLater(c.logout(), throwsStateError);
    c.dispose();
    await s.close();
    s = await LocalStore.open(factory: databaseFactoryFfi, file: file);
    c = DriverController(s, vault);
    await c.init();
    await idle(c);
    expect(c.outbox.length, 1);
    expect(c.stops('route').first['code'], '000042');
    // Otro actor modificó el mismo pedido mientras el dispositivo no tenía conexión.
    revision = 1;
    status = 'failed';
    (r['shipments'] as List)[0]['outcome_revision'] = 1;
    (r['shipments'] as List)[0]['delivery_status'] = 'failed';
    offline = false;
    await c.sync();
    expect(c.outbox.single['state'], 'conflict');
    expect(status, 'failed');
    await c.retryReviewed(c.outbox.single);
    await idle(c);
    expect(c.outbox, isEmpty);
    expect(status, 'delivered');
    expect(revision, 2);
    expect(posts, 2);
  });
  test('No permite HTTP público ni claves/credenciales en URL', () {
    expect(
      () => DriverApi('http://untrusted.example/api'),
      throwsArgumentError,
    );
    expect(
      () => DriverApi('https://user:pin@example.org/api'),
      throwsArgumentError,
    );
    expect(
      () => DriverApi('https://example.org/api?key=secret'),
      throwsArgumentError,
    );
  });
  testWidgets('Login usable en teléfono pequeño sin overflow', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final s = (await tester.runAsync(
      () => LocalStore.open(
        factory: databaseFactoryFfi,
        file: inMemoryDatabasePath,
      ),
    ))!;
    final c = DriverController(s, MemoryVault())..ready = true;
    await tester.pumpWidget(DriverApp(controller: c));
    expect(find.text('TACHI · Conductor'), findsOneWidget);
    expect(find.byKey(const Key('login-code')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    c.dispose();
    await tester.runAsync(() => s.close());
  });
}
