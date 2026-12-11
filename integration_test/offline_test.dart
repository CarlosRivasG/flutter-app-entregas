import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:http/http.dart' as http;
import 'package:sqflite/sqflite.dart';
import 'package:tachi_conductor/controller.dart';
import 'package:tachi_conductor/main.dart';
import 'package:tachi_conductor/store.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const base = String.fromEnvironment('TEST_API');
  final control = base.replaceFirst(RegExp(r'/api$'), '');
  Future<void> gate(bool offline) async {
    final r = await http.post(
      Uri.parse('$control/_test/network'),
      body: jsonEncode({'offline': offline}),
    );
    expect(r.statusCode, 200);
  }

  Future<void> shot(String name) async {
    final r = await http.post(
      Uri.parse('$control/_test/screenshot'),
      body: jsonEncode({'name': name}),
    );
    expect(r.statusCode, 200);
  }

  testWidgets(
    'Ruta Android: inicio, SQLite offline, reinicio, foto, sincronización y cierre',
    (tester) async {
      Future<void> wait(bool Function() condition) async {
        final until = DateTime.now().add(const Duration(seconds: 45));
        while (!condition()) {
          if (DateTime.now().isAfter(until)) {
            fail('No se alcanzó la condición esperada en Android.');
          }
          await tester.pump(const Duration(milliseconds: 100));
        }
      }

      Future<void> tap(Key key) async {
        await tester.ensureVisible(find.byKey(key));
        await tester.tap(find.byKey(key));
        await tester.pump(const Duration(milliseconds: 200));
      }

      final path = '${await getDatabasesPath()}/tachi_integration_test.db';
      await databaseFactory.deleteDatabase(path);
      final vault = SecureVault();
      await vault.clear();
      var store = await LocalStore.open(file: path);
      var c = DriverController(store, vault);
      await c.init();
      final photo = Uint8List.fromList(
        base64Decode(const String.fromEnvironment('TEST_PHOTO')),
      );
      await tester.pumpWidget(
        DriverApp(controller: c, photoPicker: (_) async => photo),
      );
      await tester.enterText(find.byKey(const Key('server')), base);
      await tester.enterText(
        find.byKey(const Key('login-code')),
        const String.fromEnvironment('TEST_LOGIN'),
      );
      await tester.enterText(
        find.byKey(const Key('login-pin')),
        const String.fromEnvironment('TEST_PIN'),
      );
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      await tap(const Key('login'));
      await wait(() => !c.needsLogin && !c.syncing && c.routes.isNotEmpty);
      await shot('routes');
      final routeId = c.routes.first['id'] as String;
      await tap(ValueKey('route-$routeId'));
      await tap(const Key('choose-start'));
      await tester.enterText(find.byKey(const Key('start-lat')), '-33.45');
      await tester.enterText(find.byKey(const Key('start-lon')), '-70.65');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      await tap(const Key('save-start'));
      await wait(() => !c.syncing && c.route(routeId)?['plan'] != null);
      await gate(true);
      final first = c.stops(routeId).first['id'] as String;
      await tap(ValueKey('outcome-$first'));
      await tester.enterText(
        find.byKey(const Key('receiver')),
        'Receptor ficticio',
      );
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      await tap(const Key('gallery'));
      expect(find.byKey(const Key('photo-attached')), findsOneWidget);
      await tap(const Key('save-outcome'));
      await wait(() => !c.syncing && c.outbox.length == 1);
      expect(c.outbox.single['body']['photoBase64'], isNotEmpty);
      expect(c.message, contains('Sin conexión'));
      await shot('offline');
      await tester.pumpWidget(const SizedBox());
      c.dispose();
      await store.close();
      store = await LocalStore.open(file: path);
      c = DriverController(store, SecureVault());
      await c.init();
      await tester.pumpWidget(
        DriverApp(controller: c, photoPicker: (_) async => photo),
      );
      await wait(() => !c.syncing);
      expect(c.outbox.length, 1);
      expect(c.routes.length, 1);
      await shot('cached-restart');
      await gate(false);
      await tap(const Key('sync'));
      await wait(() => !c.syncing && c.outbox.isEmpty);
      expect(c.stops(routeId).first['photo_id'], isNotNull);
      await tap(ValueKey('route-$routeId'));
      final second =
          c
                  .stops(routeId)
                  .firstWhere((s) => s['delivery_status'] == 'pending')['id']
              as String;
      await tap(ValueKey('outcome-$second'));
      await tester.tap(find.byKey(const Key('outcome-status')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Fallido').last);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('note')),
        'No se pudo contactar',
      );
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      await tap(const Key('save-outcome'));
      await wait(
        () =>
            !c.syncing &&
            c.outbox.isEmpty &&
            c.stops(routeId).every((s) => s['delivery_status'] != 'pending'),
      );
      await shot('synced');
      await tap(const Key('complete-route'));
      await tap(const Key('confirm-complete'));
      await wait(
        () => !c.syncing && c.route(routeId)?['status'] == 'completed',
      );
      await shot('closed');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      c.dispose();
      await store.close();
      await vault.clear();
    },
  );
}
