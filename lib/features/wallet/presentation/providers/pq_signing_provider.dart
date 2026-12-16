import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../services/crypto/key_manager.dart';
import '../../../../services/crypto/pq_hybrid.dart';
import '../../../collector/presentation/providers/station_owner_providers.dart';
import '../../data/models/tagged_key_status.dart';
import '../../data/repositories/wallet_repository_impl.dart';
import 'wallet_provider.dart';

/// Human-readable label for a hybrid PQ signing suite.
String hybridSuiteDisplayName(HybridPqSuite suite) => switch (suite) {
  HybridPqSuite.hybridEd25519MlDsa65 => 'Ed25519 + ML-DSA-65',
  HybridPqSuite.hybridEd25519MlDsa87 => 'Ed25519 + ML-DSA-87',
};

/// Reads the active wallet's post-quantum hybrid key status from
/// `GET /api/wallet/:address/tagged-key`.
///
/// Returns `null` when there is no wallet on the device. Fails cleanly without
/// infinite Riverpod retry on definite 4xx / 501 responses.
final taggedKeyStatusProvider = FutureProvider.autoDispose<TaggedKeyStatus?>(
  retry: retryUnlessDefinite,
  (ref) async {
    final keys = ref.watch(keyManagerProvider);
    final address = await keys.getAddress();
    if (address == null || address.trim().isEmpty) return null;
    final result = await ref
        .read(walletRepositoryProvider)
        .getTaggedKeyStatus(address);
    final status = result.fold((failure) => throw failure, (status) => status);
    if (status.address.toLowerCase() == address.trim().toLowerCase()) {
      await keys.recordSigningMode(
        address,
        classical: status.isPristineClassical,
      );
    }
    return status;
  },
);

/// Whether the active wallet is positively known to own a weather station
/// (`true`), or unknown (`null`, which safely shows the station-owner caution
/// notice and requires its tick before a PQ upgrade).
///
/// Never returns `false` from a mobile-station-only lookup alone, because the
/// wallet may still own a personal weather station (PWS).
final pqUpgradeOwnsStationProvider = FutureProvider.autoDispose<bool?>((
  ref,
) async {
  try {
    final ledger = await ref.watch(ownerStationLedgerProvider.future);
    if (ledger.isOwner) return true;
  } catch (_) {
    // Unknown or no mobile station: stay null so the station-owner tick is kept.
  }
  return null;
});
