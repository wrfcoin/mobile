import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wrfcoin_mobile/core/network/app_network.dart';
import 'package:wrfcoin_mobile/services/storage/local_db.dart';

import '../../test_helpers/signing_networks.dart';

void main() {
  late AppDatabase db;
  setUp(() {
    AppNetwork.debugOverride(signingNetworks, saved: 'testnet');
    db = AppDatabase(NativeDatabase.memory());
  });
  tearDown(() async {
    await db.close();
    AppNetwork.debugReset();
  });

  SensorReadingsCompanion reading(int minute) => SensorReadingsCompanion.insert(
    latitude: 1,
    longitude: 2,
    pressureHpa: 1000,
    timestamp: DateTime.utc(2026, 10, 1).add(Duration(minutes: minute)),
  );

  test('default history moves forward after 5000 readings', () async {
    await db.batch((batch) {
      batch.insertAll(db.sensorReadings, List.generate(5000, reading));
    });
    final full = await db.getReadingHistory();
    expect(full, hasLength(5000));
    expect(full.first.id, 1);
    expect(full.last.id, 5000);
    await db.insertReading(reading(5000));
    final moved = await db.getReadingHistory();
    expect(moved, hasLength(5000));
    expect(moved.last.id, (await db.getLatestReading())!.id);
    expect(moved.first.id, 2);
    expect(
      moved.map((row) => row.id),
      orderedEquals(List.generate(5000, (i) => i + 2)),
    );
  });

  test(
    'ties prefer newer IDs and retain chronological device history',
    () async {
      await db.insertReading(reading(10));
      await db.insertReading(reading(5));
      AppNetwork.activate('mainnet');
      await db.insertReading(reading(5));
      await db.insertReading(reading(1));
      final history = await db.getReadingHistory(limit: 2);
      expect(history.map((r) => r.id), [3, 1]);
      expect((await db.getUnsyncedReadings()).map((r) => r.id), [4, 3]);
      expect(await db.getReadingHistory(limit: 0), isEmpty);
    },
  );
}
