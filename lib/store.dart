import 'dart:convert';

import 'package:path/path.dart' as path;
import 'package:sqflite/sqflite.dart';

class LocalStore {
  final Database db;
  LocalStore(this.db);
  static Future<LocalStore> open({
    DatabaseFactory? factory,
    String? file,
  }) async {
    final f = factory ?? databaseFactory;
    final db = await f.openDatabase(
      file ?? path.join(await f.getDatabasesPath(), 'tachi_driver.db'),
      options: OpenDatabaseOptions(
        version: 1,
        onConfigure: (d) async {
          await d.execute('PRAGMA secure_delete=ON');
        },
        onCreate: (d, _) async {
          await d.execute(
            'CREATE TABLE routes(owner TEXT NOT NULL,id TEXT NOT NULL,data TEXT NOT NULL,PRIMARY KEY(owner,id))',
          );
          await d.execute(
            'CREATE TABLE outbox(seq INTEGER PRIMARY KEY AUTOINCREMENT,event_id TEXT UNIQUE NOT NULL,owner TEXT NOT NULL,route_id TEXT NOT NULL,kind TEXT NOT NULL,stop_id TEXT NOT NULL,payload TEXT NOT NULL,state TEXT NOT NULL DEFAULT \'pending\',error TEXT)',
          );
          await d.execute(
            'CREATE TABLE settings(key TEXT PRIMARY KEY,value TEXT NOT NULL)',
          );
        },
      ),
    );
    return LocalStore(db);
  }

  Future<void> putRoutes(
    String owner,
    List<Map<String, dynamic>> routes,
  ) async {
    await db.transaction((tx) async {
      await tx.delete('routes', where: 'owner=?', whereArgs: [owner]);
      for (final r in routes) {
        await tx.insert('routes', {
          'owner': owner,
          'id': r['id'],
          'data': jsonEncode(r),
        });
      }
    });
  }

  Future<List<Map<String, dynamic>>> routes(String owner) async =>
      (await db.query('routes', where: 'owner=?', whereArgs: [owner]))
          .map((r) => jsonDecode(r['data'] as String) as Map<String, dynamic>)
          .toList();
  Future<List<Map<String, dynamic>>> pending(String owner) async =>
      (await db.query(
            'outbox',
            where: 'owner=?',
            whereArgs: [owner],
            orderBy: 'seq',
          ))
          .map(
            (r) => {
              ...r,
              'body': jsonDecode(r['payload'] as String),
              'failure': r['error'] == null
                  ? null
                  : jsonDecode(r['error'] as String),
            },
          )
          .toList();
  Future<void> enqueue(
    String owner,
    String route,
    String kind,
    String stop,
    Map<String, dynamic> body,
  ) async {
    await db.transaction((tx) async {
      if ((await tx.query(
        'outbox',
        where: 'owner=? AND route_id=? AND kind=? AND stop_id=?',
        whereArgs: [owner, route, kind, stop],
      )).isNotEmpty) {
        throw StateError(
          'Ese pedido/acción ya tiene un pendiente. Sincroniza o resuelve su conflicto primero.',
        );
      }
      await tx.insert('outbox', {
        'owner': owner,
        'route_id': route,
        'kind': kind,
        'stop_id': stop,
        'event_id': body['eventId'],
        'payload': jsonEncode(body),
      });
    });
  }

  Future<void> remove(String id) =>
      db.delete('outbox', where: 'event_id=?', whereArgs: [id]);
  Future<void> conflict(String id, Map<String, dynamic> error) => db.update(
    'outbox',
    {'state': 'conflict', 'error': jsonEncode(error)},
    where: 'event_id=?',
    whereArgs: [id],
  );
  Future<void> replace(String id, Map<String, dynamic> body) => db.update(
    'outbox',
    {
      'event_id': body['eventId'],
      'payload': jsonEncode(body),
      'state': 'pending',
      'error': null,
    },
    where: 'event_id=?',
    whereArgs: [id],
  );
  Future<void> close() => db.close();
}
