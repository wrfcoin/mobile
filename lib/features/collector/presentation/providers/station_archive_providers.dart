import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/feature_flags/build_flags.dart';
import '../../../../services/api/api_client.dart';
import '../../../../services/crypto/key_manager.dart';
import '../../../../services/crypto/station_signing.dart';
import '../../../wallet/presentation/providers/wallet_provider.dart';
import '../../data/services/station_archive_service.dart';

final stationArchiveServiceProvider = Provider<StationArchiveService>((ref) {
  final client = ref.read(apiClientProvider);
  final keyManager = ref.read(keyManagerProvider);
  return StationArchiveService(
    dio: client.dio,
    openSession: () =>
        StationSigningService(keyManager: keyManager).openSession(),
    hasSession: client.ensureWalletSession,
  );
});

/// The active wallet's address, or null when there is nothing to ask: the build
/// flag is off, or there is no wallet.
final stationArchiveWalletProvider = FutureProvider.autoDispose<String?>((
  ref,
) async {
  if (!ref.watch(stationArchiveEnabledProvider)) return null;
  return (await ref.watch(walletProvider.future))?.address.trim().toLowerCase();
});

/// The archive question for one wallet's own phone station. Null: not offered.
final stationArchiveProvider = FutureProvider.autoDispose
    .family<ArchiveConsentView?, String>(
      retry: (_, _) => null,
      (ref, owner) => ref.read(stationArchiveServiceProvider).read(owner),
    );
