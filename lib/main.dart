import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:geolocator/geolocator.dart';
import 'package:image_picker/image_picker.dart';
import 'package:url_launcher/url_launcher.dart';

import 'controller.dart';
import 'store.dart';

typedef PhotoPicker = Future<Uint8List?> Function(ImageSource source);
Future<Uint8List?> cameraPhoto(ImageSource source) async {
  final image = await ImagePicker().pickImage(
    source: source,
    maxWidth: 1600,
    maxHeight: 1600,
    imageQuality: 65,
  );
  if (image == null) { return null; }
  try { return await image.readAsBytes(); }
  finally {
    // Solo archivos de la caché privada; nunca borrar el original de la galería.
    try {
      final cache = await Directory.systemTemp.resolveSymbolicLinks();
      final file = File(image.path);
      final resolved = await file.resolveSymbolicLinks();
      if (resolved.startsWith('$cache${Platform.pathSeparator}')) { await file.delete(); }
    } catch (_) { /* La limpieza de caché no debe perder una captura ya leída. */ }
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final c = DriverController(await LocalStore.open(), SecureVault());
  await c.init();
  runApp(DriverApp(controller: c));
}

class DriverApp extends StatefulWidget {
  final DriverController controller;
  final PhotoPicker? photoPicker;
  const DriverApp({super.key, required this.controller, this.photoPicker});
  @override
  State<DriverApp> createState() => _DriverAppState();
}

class _DriverAppState extends State<DriverApp> {
  String? routeId, stopId;
  bool choosingStart = false;
  DriverController get c => widget.controller;
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Tachi Conductor',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff007d79)),
      useMaterial3: true,
    ),
    home: AnimatedBuilder(
      animation: c,
      builder: (context, _) {
        if (!c.ready) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }
        if (c.needsLogin) return LoginPage(controller: c);
        final route = routeId == null ? null : c.route(routeId!);
        final stop = stopId == null || routeId == null
            ? null
            : c.stops(routeId!).where((s) => s['id'] == stopId).firstOrNull;
        return Scaffold(
          appBar: AppBar(
            title: Text(
              choosingStart
                  ? 'Inicio elegido'
                  : stop != null
                  ? 'Registrar resultado'
                  : route?['name'] ?? 'Mis rutas',
            ),
            leading: routeId == null
                ? null
                : IconButton(
                    tooltip: 'Volver',
                    icon: const Icon(Icons.arrow_back),
                    onPressed: () => setState(() {
                      if (stopId != null) {
                        stopId = null;
                      } else if (choosingStart) {
                        choosingStart = false;
                      } else {
                        routeId = null;
                      }
                    }),
                  ),
            actions: [
              IconButton(
                key: const Key('sync'),
                tooltip: 'Sincronizar',
                onPressed: c.syncing ? null : c.sync,
                icon: const Icon(Icons.sync),
              ),
              IconButton(
                tooltip: 'Cerrar sesión',
                onPressed: () async {
                  try {
                    await c.logout();
                    if (mounted) {
                      setState(() {
                        routeId = null;
                        stopId = null;
                        choosingStart = false;
                      });
                    }
                  } catch (e) {
                    if (context.mounted) notice(context, e);
                  }
                },
                icon: const Icon(Icons.logout),
              ),
            ],
          ),
          body: SafeArea(
            child: Column(
              children: [
                if (c.syncing) const LinearProgressIndicator(),
                if (c.message.isNotEmpty)
                  Container(
                    width: double.infinity,
                    color: const Color(0xffedf5f4),
                    padding: const EdgeInsets.all(12),
                    child: Text(
                      c.message,
                      key: const Key('connection-message'),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  child: Text(
                    '${c.name} · ${c.outbox.length} pendientes de sincronizar',
                    key: const Key('pending-count'),
                  ),
                ),
                Expanded(
                  child: choosingStart && route != null
                      ? StartPage(
                          controller: c,
                          route: route,
                          onDone: () => setState(() => choosingStart = false),
                        )
                      : stop != null && route != null
                      ? OutcomePage(
                          key: ValueKey(stopId),
                          controller: c,
                          route: route,
                          stop: stop,
                          photoPicker: widget.photoPicker ?? cameraPhoto,
                          onDone: () => setState(() => stopId = null),
                        )
                      : route != null
                      ? RoutePage(
                          controller: c,
                          route: route,
                          onStart: () => setState(() => choosingStart = true),
                          onStop: (id) => setState(() => stopId = id),
                        )
                      : ListView(
                          padding: const EdgeInsets.all(16),
                          children: [
                            const Text(
                              'Descarga tus rutas con conexión antes de salir. Los resultados se guardan primero en SQLite. Sin notificaciones push.',
                            ),
                            ...c.routes.map(
                              (r) => Card(
                                child: ListTile(
                                  key: ValueKey('route-${r['id']}'),
                                  title: Text(r['name']),
                                  subtitle: Text(
                                    '${r['date']} · ${r['status'] == 'completed' ? 'Cerrada' : 'Abierta'} · ${(r['shipments'] as List).length} pedidos',
                                  ),
                                  trailing: const Icon(Icons.chevron_right),
                                  onTap: () =>
                                      setState(() => routeId = r['id']),
                                ),
                              ),
                            ),
                            if (c.routes.isEmpty)
                              const Padding(
                                padding: EdgeInsets.all(24),
                                child: Text(
                                  'No hay rutas despachadas para tu cuenta. Pide al operador que asigne y despache.',
                                ),
                              ),
                            PendingPanel(controller: c),
                          ],
                        ),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}

void notice(BuildContext context, Object e) =>
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(e.toString())));

class LoginPage extends StatefulWidget {
  final DriverController controller;
  const LoginPage({super.key, required this.controller});
  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final base = TextEditingController(
        text: const String.fromEnvironment(
          'BASE_URL',
          defaultValue: 'http://127.0.0.1:3000/api',
        ),
      ),
      code = TextEditingController(),
      pin = TextEditingController();
  bool busy = false;
  String error = '';
  @override
  void dispose() {
    base.dispose();
    code.dispose();
    pin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Icon(
                  Icons.local_shipping_outlined,
                  size: 60,
                  color: Color(0xff007d79),
                ),
                const SizedBox(height: 16),
                const Text(
                  'TACHI · Conductor',
                  style: TextStyle(fontSize: 28, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Acceso personal entregado por el operador. No uses el PIN de otro conductor.',
                ),
                const SizedBox(height: 20),
                TextField(
                  key: const Key('server'),
                  controller: base,
                  decoration: const InputDecoration(labelText: 'Servidor /api'),
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                ),
                TextField(
                  key: const Key('login-code'),
                  controller: code,
                  decoration: const InputDecoration(
                    labelText: 'Código de acceso DRV',
                  ),
                  textCapitalization: TextCapitalization.characters,
                  autocorrect: false,
                ),
                TextField(
                  key: const Key('login-pin'),
                  controller: pin,
                  decoration: const InputDecoration(
                    labelText: 'PIN de 8 dígitos',
                  ),
                  obscureText: true,
                  keyboardType: TextInputType.number,
                  maxLength: 8,
                  autocorrect: false,
                ),
                if (error.isNotEmpty)
                  Text(error, style: const TextStyle(color: Colors.red)),
                if (widget.controller.message.isNotEmpty)
                  Text(widget.controller.message),
                const SizedBox(height: 16),
                FilledButton(
                  key: const Key('login'),
                  onPressed: busy
                      ? null
                      : () async {
                          setState(() {
                            busy = true;
                            error = '';
                          });
                          try {
                            await widget.controller.login(
                              base.text,
                              code.text,
                              pin.text,
                            );
                          } catch (e) {
                            if (mounted) setState(() => error = e.toString());
                          } finally {
                            if (mounted) setState(() => busy = false);
                          }
                        },
                  child: Text(busy ? 'Ingresando…' : 'Ingresar'),
                ),
                const SizedBox(height: 16),
                const Text(
                  'Piloto Android por USB: adb reverse tcp:3000 tcp:3000. En producción se requiere HTTPS y un despliegue seguro. No se almacenan PIN ni claves de mapas en SQLite.',
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

class RoutePage extends StatelessWidget {
  final DriverController controller;
  final Map<String, dynamic> route;
  final VoidCallback onStart;
  final ValueChanged<String> onStop;
  const RoutePage({
    super.key,
    required this.controller,
    required this.route,
    required this.onStart,
    required this.onStop,
  });
  @override
  Widget build(BuildContext context) {
    final stops = controller.stops(route['id']);
    final open = route['status'] == 'dispatched';
    final plan = route['plan'];
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          '${route['date']} · ${route['plate'] ?? ''} · ${open ? 'Ruta abierta' : 'Ruta cerrada'}',
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
        if (plan != null)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                'Inicio: ${plan['origin']['latitude']}, ${plan['origin']['longitude']}\n${plan['mode'] == 'road'
                    ? 'Red vial: ${((plan['distanceMeters'] as num) / 1000).toStringAsFixed(2)} km; ${((plan['durationSeconds'] as num) / 60).ceil()} min de conducción, no ETA'
                    : plan['mode'] == 'proximity'
                    ? 'Proximidad en línea recta, no calles'
                    : 'Orden manual conservado'}\n${plan['limitations']}',
              ),
            ),
          ),
        if (open)
          FilledButton.tonal(
            key: const Key('choose-start'),
            onPressed: onStart,
            child: const Text('Elegir inicio y calcular orden'),
          ),
        const Text(
          'Navegación externa solo al solicitarla. Fotos opcionales de respaldo; no equivalen a verificación física automática.',
        ),
        ...stops.asMap().entries.map((entry) {
          final s = entry.value;
          final pending = s['_pending'] != null;
          return Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${entry.key + 1}. ${s['code']}',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  Text(s['title']),
                  Text('${s['address']}, ${s['commune']}'),
                  if ('${s['details']?['department'] ?? ''}'.isNotEmpty)
                    Text('Depto: ${s['details']['department']}'),
                  if ('${s['details']?['extra'] ?? ''}'.isNotEmpty)
                    Text(s['details']['extra']),
                  if ('${s['details']?['phone'] ?? ''}'.isNotEmpty)
                    Text('Contacto: ${s['details']['phone']}'),
                  Text(
                    '${s['delivery_status'] == 'pending'
                        ? 'Pendiente'
                        : s['delivery_status'] == 'delivered'
                        ? 'Entregado'
                        : 'Fallido'}${pending ? ' · Guardado en teléfono (${s['_pending']})' : ''}',
                    key: ValueKey('status-${s['id']}'),
                  ),
                  if (s['photo_id'] != null)
                    const Text('Foto confirmada en servidor'),
                  Wrap(
                    spacing: 8,
                    children: [
                      if (open)
                        FilledButton(
                          key: ValueKey('outcome-${s['id']}'),
                          onPressed: pending ? null : () => onStop(s['id']),
                          child: const Text('Registrar resultado'),
                        ),
                      TextButton(
                        onPressed: () async {
                          final yes = await showDialog<bool>(
                            context: context,
                            builder: (ctx) => AlertDialog(
                              title: const Text('Abrir navegación externa'),
                              content: const Text(
                                'Se enviará la dirección o coordenadas a Google Maps al continuar. Revisa sus condiciones y privacidad. Requiere conexión o mapas descargados en esa app.',
                              ),
                              actions: [
                                TextButton(
                                  onPressed: () => Navigator.pop(ctx, false),
                                  child: const Text('Cancelar'),
                                ),
                                TextButton(
                                  onPressed: () => Navigator.pop(ctx, true),
                                  child: const Text('Continuar'),
                                ),
                              ],
                            ),
                          );
                          if (yes != true) return;
                          final destination =
                              s['latitude'] != null && s['longitude'] != null
                              ? '${s['latitude']},${s['longitude']}'
                              : '${s['address']}, ${s['commune']}, Chile';
                          try {
                            if (!await launchUrl(
                              Uri.https('www.google.com', '/maps/dir/', {
                                'api': '1',
                                'destination': destination,
                                'travelmode': 'driving',
                              }),
                              mode: LaunchMode.externalApplication,
                            )) {
                              throw StateError(
                                'No hay aplicación de navegación disponible.',
                              );
                            }
                          } catch (e) {
                            if (context.mounted) notice(context, e);
                          }
                        },
                        child: const Text('Navegar'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        }),
        PendingPanel(controller: controller, routeId: route['id']),
        if (open)
          FilledButton(
            key: const Key('complete-route'),
            onPressed:
                stops.any((s) => s['delivery_status'] == 'pending') ||
                    controller.outbox.isNotEmpty
                ? null
                : () async {
                    final ok = await showDialog<bool>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: const Text('Cerrar ruta'),
                        content: const Text(
                          'Se conservarán los entregados y fallidos. Después no podrás corregir resultados.',
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(ctx, false),
                            child: const Text('Cancelar'),
                          ),
                          TextButton(
                            key: const Key('confirm-complete'),
                            onPressed: () => Navigator.pop(ctx, true),
                            child: const Text('Confirmar cierre'),
                          ),
                        ],
                      ),
                    );
                    if (ok == true) {
                      try {
                        await controller.complete(route['id']);
                      } catch (e) {
                        if (context.mounted) notice(context, e);
                      }
                    }
                  },
            child: const Text('Cerrar mi ruta'),
          ),
      ],
    );
  }
}

class OutcomePage extends StatefulWidget {
  final DriverController controller;
  final Map<String, dynamic> route, stop;
  final PhotoPicker photoPicker;
  final VoidCallback onDone;
  const OutcomePage({
    super.key,
    required this.controller,
    required this.route,
    required this.stop,
    required this.photoPicker,
    required this.onDone,
  });
  @override
  State<OutcomePage> createState() => _OutcomePageState();
}

class _OutcomePageState extends State<OutcomePage> {
  final note = TextEditingController(), receiver = TextEditingController();
  String status = 'delivered', error = '';
  Uint8List? photo;
  bool busy = false;
  @override
  void dispose() {
    note.dispose();
    receiver.dispose();
    super.dispose();
  }

  Future<void> pick(ImageSource source) async {
    setState(() => busy = true);
    try {
      final bytes = await widget.photoPicker(source);
      if (bytes != null) {
        if (bytes.length > 1048576) {
          throw StateError(
            'Foto mayor de 1 MB. Elige otra o reduce su tamaño.',
          );
        }
        if (mounted) setState(() => photo = bytes);
      }
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      Text(
        widget.stop['code'],
        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 20),
      ),
      Text('${widget.stop['address']}, ${widget.stop['commune']}'),
      DropdownButtonFormField<String>(
        key: const Key('outcome-status'),
        initialValue: status,
        decoration: const InputDecoration(labelText: 'Resultado'),
        items: const [
          DropdownMenuItem(value: 'delivered', child: Text('Entregado')),
          DropdownMenuItem(value: 'failed', child: Text('Fallido')),
        ],
        onChanged: busy ? null : (v) => setState(() => status = v!),
      ),
      if (status == 'delivered')
        TextField(
          key: const Key('receiver'),
          controller: receiver,
          maxLength: 120,
          decoration: const InputDecoration(
            labelText: 'Nombre del receptor (opcional)',
          ),
        ),
      TextField(
        key: const Key('note'),
        controller: note,
        maxLength: 2000,
        maxLines: 3,
        decoration: InputDecoration(
          labelText: status == 'failed'
              ? 'Motivo del fallo (obligatorio)'
              : 'Observación',
        ),
      ),
      Wrap(
        spacing: 8,
        children: [
          OutlinedButton(
            key: const Key('camera'),
            onPressed: busy ? null : () => pick(ImageSource.camera),
            child: const Text('Tomar foto'),
          ),
          OutlinedButton(
            key: const Key('gallery'),
            onPressed: busy ? null : () => pick(ImageSource.gallery),
            child: const Text('Elegir foto'),
          ),
        ],
      ),
      if (photo != null) ...[
        const Text(
          'Foto adjunta (pendiente de envío)',
          key: Key('photo-attached'),
        ),
        Image.memory(
          photo!,
          height: 140,
          errorBuilder: (_, _, _) => const Text('No se puede leer la imagen'),
        ),
        TextButton(
          onPressed: busy ? null : () => setState(() => photo = null),
          child: const Text('Quitar foto'),
        ),
      ],
      const Text(
        'La foto se guarda con el resultado en SQLite, incluso sin señal. Máximo 1 MB; el servidor la valida y elimina EXIF.',
      ),
      if (error.isNotEmpty)
        Text(error, style: const TextStyle(color: Colors.red)),
      FilledButton(
        key: const Key('save-outcome'),
        onPressed: busy
            ? null
            : () async {
                setState(() {
                  busy = true;
                  error = '';
                });
                try {
                  await widget.controller.saveOutcome(
                    widget.route['id'],
                    widget.stop,
                    status,
                    note.text,
                    receiver.text,
                    photo,
                  );
                  widget.onDone();
                } catch (e) {
                  if (mounted) setState(() => error = e.toString());
                } finally {
                  if (mounted) setState(() => busy = false);
                }
              },
        child: const Text('Guardar en este teléfono'),
      ),
    ],
  );
}

class StartPage extends StatefulWidget {
  final DriverController controller;
  final Map<String, dynamic> route;
  final VoidCallback onDone;
  const StartPage({
    super.key,
    required this.controller,
    required this.route,
    required this.onDone,
  });
  @override
  State<StartPage> createState() => _StartPageState();
}

class _StartPageState extends State<StartPage> {
  final lat = TextEditingController(),
      lon = TextEditingController(),
      label = TextEditingController();
  String mode = 'manual', error = '';
  bool consent = false, busy = false;
  @override
  void dispose() {
    lat.dispose();
    lon.dispose();
    label.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      const Text(
        'Tú eliges el inicio. No se solicita GPS automáticamente ni se cambia el snapshot del despacho del operador.',
      ),
      TextField(
        key: const Key('start-lat'),
        controller: lat,
        keyboardType: const TextInputType.numberWithOptions(
          decimal: true,
          signed: true,
        ),
        decoration: const InputDecoration(labelText: 'Latitud'),
      ),
      TextField(
        key: const Key('start-lon'),
        controller: lon,
        keyboardType: const TextInputType.numberWithOptions(
          decimal: true,
          signed: true,
        ),
        decoration: const InputDecoration(labelText: 'Longitud'),
      ),
      TextField(
        controller: label,
        maxLength: 200,
        decoration: const InputDecoration(
          labelText: 'Nombre del inicio (opcional)',
        ),
      ),
      OutlinedButton(
        onPressed: busy
            ? null
            : () async {
                setState(() => busy = true);
                try {
                  if (!await Geolocator.isLocationServiceEnabled()) {
                    throw StateError(
                      'Activa la ubicación o ingresa coordenadas manuales.',
                    );
                  }
                  var permission = await Geolocator.checkPermission();
                  if (permission == LocationPermission.denied) {
                    permission = await Geolocator.requestPermission();
                  }
                  if (permission == LocationPermission.denied ||
                      permission == LocationPermission.deniedForever) {
                    throw StateError(
                      'Permiso no concedido. Puedes ingresar el inicio manualmente.',
                    );
                  }
                  final p = await Geolocator.getCurrentPosition(
                    locationSettings: const LocationSettings(
                      accuracy: LocationAccuracy.high,
                      timeLimit: Duration(seconds: 15),
                    ),
                  );
                  lat.text = '${p.latitude}';
                  lon.text = '${p.longitude}';
                } catch (e) {
                  if (mounted) setState(() => error = e.toString());
                } finally {
                  if (mounted) setState(() => busy = false);
                }
              },
        child: const Text('Usar ubicación de este teléfono'),
      ),
      DropdownButtonFormField<String>(
        key: const Key('start-mode'),
        initialValue: mode,
        decoration: const InputDecoration(
          labelText: 'Orden de pedidos pendientes',
        ),
        items: [
          const DropdownMenuItem(
            value: 'manual',
            child: Text('Conservar orden manual'),
          ),
          const DropdownMenuItem(
            value: 'proximity',
            child: Text('Proximidad en línea recta'),
          ),
          if (widget.controller.providerConfigured)
            const DropdownMenuItem(
              value: 'road',
              child: Text('Cálculo vial del proveedor'),
            ),
        ],
        onChanged: busy ? null : (v) => setState(() => mode = v!),
      ),
      if (mode == 'road')
        CheckboxListTile(
          value: consent,
          onChanged: (v) => setState(() => consent = v!),
          title: const Text(
            'Autorizo enviar coordenadas a openrouteservice; revisé cuota y privacidad',
          ),
        ),
      const Text(
        'El cálculo se confirma con conexión. Proximidad no significa calles ni ETA. Sin proveedor no se inventan distancias viales. El plan vial no incluye tráfico/servicio/ventanas/capacidades.',
      ),
      if (error.isNotEmpty)
        Text(error, style: const TextStyle(color: Colors.red)),
      FilledButton(
        key: const Key('save-start'),
        onPressed: busy
            ? null
            : () async {
                try {
                  await widget.controller.start(
                    widget.route['id'],
                    double.parse(lat.text.replaceAll(',', '.')),
                    double.parse(lon.text.replaceAll(',', '.')),
                    label.text,
                    mode,
                    consent,
                  );
                  widget.onDone();
                } catch (e) {
                  setState(() => error = e.toString());
                }
              },
        child: const Text('Guardar inicio y solicitar orden'),
      ),
    ],
  );
}

class PendingPanel extends StatelessWidget {
  final DriverController controller;
  final String? routeId;
  const PendingPanel({super.key, required this.controller, this.routeId});
  @override
  Widget build(BuildContext context) => Column(
    children: controller.outbox
        .where((r) => routeId == null || r['route_id'] == routeId)
        .map(
          (r) => Card(
            color: r['state'] == 'conflict'
                ? const Color(0xffffeddc)
                : const Color(0xffedf5f4),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${r['kind'] == 'outcomes'
                        ? 'Resultado de pedido'
                        : r['kind'] == 'start-plan'
                        ? 'Inicio/plan'
                        : 'Cierre de ruta'} · ${r['state'] == 'conflict' ? 'Conflicto, no se sobrescribió' : 'Pendiente en SQLite'}',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  if (r['failure'] != null)
                    Text(
                      '${r['failure']['message']}\nServidor: ${r['failure']['current']?['delivery_status'] ?? 'ver ruta'} · Teléfono: ${r['body']['status'] ?? 'acción pendiente'}',
                    ),
                  Wrap(
                    spacing: 8,
                    children: [
                      if (r['kind'] == 'outcomes' &&
                          r['failure']?['current']?['outcome_revision']
                              is int &&
                          r['failure']?['routeStatus'] == 'dispatched')
                        TextButton(
                          onPressed: () async {
                            final ok = await confirm(
                              context,
                              'Revisé ambos resultados y quiero reemplazar el servidor por el resultado del teléfono.',
                            );
                            if (ok == true) await controller.retryReviewed(r);
                          },
                          child: const Text('Revisar y reenviar'),
                        ),
                      TextButton(
                        onPressed: () async {
                          final ok = await confirm(
                            context,
                            '¿Descartar este pendiente y su foto local? No se borra nada del servidor. Esta acción no se puede deshacer.',
                          );
                          if (ok == true) {
                            await controller.discard(r['event_id']);
                          }
                        },
                        child: const Text('Descartar local'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        )
        .toList(),
  );
  Future<bool?> confirm(BuildContext context, String text) => showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Decisión sobre pendiente local'),
      content: Text(text),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('Cancelar'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('Confirmar'),
        ),
      ],
    ),
  );
}
