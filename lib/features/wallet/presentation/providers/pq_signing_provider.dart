import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../services/api/api_client.dart';
import '../../../../services/crypto/key_manager.dart';
import '../../../../services/crypto/pq_hybrid.dart';
import '../../../collector/data/services/station_ownership_check.dart';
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

/// Whether the active wallet owns a weather station; `null` when that could not
/// be checked. The upgrade is offered only on `false`, which needs every check
/// to have answered (see [StationOwnershipCheck]). Refreshing reads again.
final pqUpgradeOwnsStationProvider = FutureProvider.autoDispose<bool?>(
  retry: (_, _) => null,
  (ref) async {
    final address = await ref.watch(keyManagerProvider).getAddress();
    if (address == null || address.trim().isEmpty) return null;
    return StationOwnershipCheck(
      ref.read(apiClientProvider),
    ).ownsStation(address);
  },
);
