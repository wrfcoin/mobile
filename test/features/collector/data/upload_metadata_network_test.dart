import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wrfcoin_mobile/core/network/app_network.dart';
import 'package:wrfcoin_mobile/features/collector/data/repositories/collector_repository_impl.dart';
import 'package:wrfcoin_mobile/services/storage/local_db.dart';

import '../../../test_helpers/signing_networks.dart';

void main() {
  test(
    'the legacy upload time belongs to testnet and survives a switch',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      AppNetwork.debugOverride(signingNetworks, saved: 'mainnet');
      addTearDown(AppNetwork.debugReset);
      final then = DateTime(2026, 12, 1, 10);
      await db.upsertSyncMetadata(
        syncTableName: 'sensor_readings',
        lastSyncAt: then,
        pendingCount: 1,
      );
      Future<SyncMetadataEntry?> current() =>
          db.getSyncMetadata(sensorReadingsSyncTableName);
      expect(await current(), isNull);
      await db.upsertSyncMetadata(
        syncTableName: sensorReadingsSyncTableName,
        lastSyncAt: then.add(const Duration(hours: 1)),
        lastSyncError: 'offline',
        pendingCount: 2,
      );
      AppNetwork.activate('testnet');
      expect((await current())?.lastSyncAt, then);
      expect((await current())?.lastSyncError, isNull);
      expect((await current())?.pendingCount, 1);
      AppNetwork.activate('mainnet');
      expect((await current())?.lastSyncAt, then.add(const Duration(hours: 1)));
      expect((await current())?.lastSyncError, 'offline');
      expect((await current())?.pendingCount, 2);
      await clearReadingMetadata(db);
      expect(await current(), isNull);
      AppNetwork.activate('testnet');
      expect(await current(), isNull);
    },
  );
}
