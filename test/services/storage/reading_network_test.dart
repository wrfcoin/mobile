import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart' as sql;
import 'package:wrfcoin_mobile/core/network/app_network.dart';
import 'package:wrfcoin_mobile/services/storage/local_db.dart';

import '../../test_helpers/signing_networks.dart';

/// A queued reading belongs to the network that was selected when it was
/// taken, and is only ever offered for upload there.
void main() {
  final at = DateTime.utc(2026, 12, 1, 12);
  late AppDatabase db;

  setUp(() {
    AppNetwork.debugOverride(signingNetworks, saved: 'testnet');
    db = AppDatabase(NativeDatabase.memory());
  });
  tearDown(() async {
    AppNetwork.debugReset();
    await db.close();
  });

  Future<int> take(double pressure, {Duration after = Duration.zero}) =>
      db.insertReading(
        SensorReadingsCompanion.insert(
          latitude: 1,
          longitude: 2,
          pressureHpa: pressure,
          timestamp: at.add(after),
        ),
      );
  Future<List<double>> queued() async =>
      [for (final r in await db.getUnsyncedReadings()) r.pressureHpa];

  test('the queue, its count and its newest reading are per network', () async {
    await take(1001);
    AppNetwork.activate('mainnet');
    expect(await queued(), isEmpty);
    expect(await db.getPendingSyncCount(), 0);
    expect(await db.getLatestUnsyncedReading(), isNull);
    await take(1002, after: const Duration(minutes: 1));
    expect(await queued(), [1002]);
    expect(await db.getPendingSyncCount(), 1);

    AppNetwork.activate('testnet');
    expect(await queued(), [1001]);
    expect(await db.getPendingSyncCount(), 1);
    expect((await db.getLatestUnsyncedReading())!.pressureHpa, 1001);
  });

  test('waiting for activation drops only that network\'s readings', () async {
    await take(1001);
    AppNetwork.activate('mainnet');
    await take(1002);
    expect(await db.dropUnactivatedReadingsWithNotice(), 1);
    expect(await queued(), isEmpty);
    AppNetwork.activate('testnet');
    expect(await queued(), [1001]);
  });

  test('old readings expire and "clear" clears, whatever the network', () async {
    await take(1001);
    AppNetwork.activate('mainnet');
    expect(
      await db.dropStaleReadingsWithNotice(at.add(const Duration(hours: 1))),
      1,
    );
    await take(1002);
    AppNetwork.activate('testnet');
    await db.clearUnsyncedReadings();
    AppNetwork.activate('mainnet');
    expect(await queued(), isEmpty);
  });

  test('the history on the phone still shows every reading', () async {
    await take(1001);
    AppNetwork.activate('mainnet');
    await take(1002);
    expect(await db.getReadingHistory(), hasLength(2));
  });

  test('opening a v5 file keeps every row, and its queue is testnet\'s', () async {
    final dir = Directory.systemTemp.createTempSync('reading_network_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/app.sqlite';
    final raw = sql.sqlite3.open(path);
    raw.execute('''
      CREATE TABLE sensor_readings (
        id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
        latitude REAL NOT NULL, longitude REAL NOT NULL, pressure_hpa REAL NOT NULL,
        timestamp INTEGER NOT NULL, synced INTEGER NOT NULL DEFAULT 0 CHECK (synced IN (0, 1)),
        source TEXT NULL, location_source TEXT NULL, location_at INTEGER NULL);
      CREATE TABLE sync_metadata_entries (
        id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
        sync_table_name TEXT NOT NULL, last_sync_at INTEGER NULL, last_sync_attempt_at INTEGER NULL,
        last_sync_error TEXT NULL, pending_count INTEGER NOT NULL DEFAULT 0);
    ''');
    raw.execute(
      'INSERT INTO sensor_readings '
      '(id, latitude, longitude, pressure_hpa, timestamp, synced, source) VALUES '
      "(5, 10.1, 20.5, 1013.25, 1790000000, 0, 'service'),"
      "(6, 10.1, 20.5, 1001.5, 1790000100, 1, 'service')",
    );
    raw.execute('PRAGMA user_version = 5');
    raw.close();

    final old = AppDatabase(NativeDatabase(File(path)));
    addTearDown(old.close);
    final history = await old.getReadingHistory();
    expect(history.map((r) => (r.id, r.pressureHpa, r.synced, r.source)), [
      (5, 1013.25, false, 'service'),
      (6, 1001.5, true, 'service'),
    ]);
    expect(await old.getPendingSyncCount(), 1);
    expect((await old.getUnsyncedReadings()).single.id, 5);
    AppNetwork.activate('mainnet');
    expect(await old.getPendingSyncCount(), 0);
    expect(await old.getUnsyncedReadings(), isEmpty);
  });
}
