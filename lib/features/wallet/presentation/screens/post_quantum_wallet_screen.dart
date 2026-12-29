import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/errors/failures.dart';
import '../../../../core/layout/responsive_layout.dart';
import '../../../../core/widgets/app_snackbars.dart';
import '../../../../services/crypto/key_manager.dart';
import '../../../../services/crypto/pq_hybrid.dart';
import '../../data/models/tagged_key_status.dart';
import '../../data/repositories/wallet_repository_impl.dart';
import '../../domain/pq_upgrade_notice.dart';
import '../providers/pq_signing_provider.dart';
import '../providers/wallet_provider.dart';
import '../widgets/pq_upgrade_notices.dart';
import '../widgets/safety_notice.dart';
import '../widgets/tx_reference_link.dart';

/// Displays the wallet's post-quantum hybrid signing status (`pq_hybrid_sig_v1`)
/// and lets the owner submit a dual-authorized `TaggedKeyUpgrade` once the
/// network activates upgrades and every required notice has been ticked.
class PostQuantumWalletScreen extends ConsumerStatefulWidget {
  const PostQuantumWalletScreen({super.key});

  @override
  ConsumerState<PostQuantumWalletScreen> createState() =>
      _PostQuantumWalletScreenState();
}

class _PostQuantumWalletScreenState
    extends ConsumerState<PostQuantumWalletScreen> {
  bool _upgrading = false;
  String? _submittedHash;

  Future<void> _upgrade(TaggedKeyStatus status) async {
    if (_upgrading || _submittedHash != null) return;
    setState(() => _upgrading = true);
    HybridPqAccount? account;
    ClassicalFallbackReservation? reservation;
    KeyManager? capturedKeyManager;
    try {
      // Capture dependencies once before any async gap so a delayed refusal
      // can still retire its own reservation after this widget is disposed.
      final keyManager = ref.read(keyManagerProvider);
      capturedKeyManager = keyManager;
      final walletRepo = ref.read(walletRepositoryProvider);
      // The upgrade cannot be undone, so ask again now: a station may have been
      // added since this screen opened.
      final owns = await ref.refresh(pqUpgradeOwnsStationProvider.future);
      if (!mounted) return;
      if (owns != false) {
        throw const ValidationFailure(
          'Nothing was sent. The upgrade waits for station owners.',
        );
      }
      if (!await keyManager.canSignTransactions()) {
        throw const ValidationFailure(
          'This legacy wallet is receive-only. Import its recovery phrase before upgrading.',
        );
      }
      if (!mounted) return;
      final address = await keyManager.getAddress();
      if (address == null ||
          address.trim().isEmpty ||
          address.trim().toLowerCase() != status.address.toLowerCase()) {
        throw const ValidationFailure(
          'Wallet changed. Review the upgrade again.',
        );
      }
      if (!mounted) return;
      final mnemonic = await keyManager.getMnemonic();
      if (!mounted) return;
      if (mnemonic == null || mnemonic.trim().isEmpty) {
        throw const AuthFailure('Authentication required to upgrade');
      }
      account = await HybridPqAccount.deriveFromMnemonic(
        mnemonic,
        suite: HybridPqSuite.hybridEd25519MlDsa65,
      );
      if (account.classicalAddress != address.trim().toLowerCase()) {
        throw const ValidationFailure(
          'Recovery phrase does not match this wallet address.',
        );
      }
      if (!mounted) return;
      reservation = await keyManager.reserveClassicalFallback(address);
      if (!mounted) {
        // Screen closed before POST went out: retire our own unused claim.
        await keyManager.clearClassicalFallbackBlockOnDefiniteRefusal(
          reservation,
        );
        return;
      }
      // PqUpgradeNotices only calls onUpgrade for an account with no station,
      // after every required tick, and the station check above just passed.
      final result = await walletRepo.submitTaggedKeyUpgrade(
        address: address,
        account: account,
        stationOwnerAcknowledged: true,
        allowlistAcknowledged: true,
        nodeBondAcknowledged: true,
      );
      final receipt = result.fold(
        (failure) => throw failure,
        (data) => data,
      );
      final hash = _extractHash(receipt);
      if (mounted) {
        setState(() => _submittedHash = hash ?? 'submitted');
        ref.invalidate(taggedKeyStatusProvider);
        ref.invalidate(walletProvider);
      }
    } catch (e) {
      var holdReleased = false;
      if (reservation != null &&
          capturedKeyManager != null &&
          isDefinitePqUpgradeRefusal(e)) {
        try {
          holdReleased = await capturedKeyManager
              .clearClassicalFallbackBlockOnDefiniteRefusal(reservation);
        } catch (_) {
          holdReleased = false;
        }
      }
      if (mounted) {
        AppSnackbars.error(
          context,
          mapPqUpgradeFailure(e, holdReleased: holdReleased),
        );
      }
    } finally {
      account?.destroy();
      if (mounted) setState(() => _upgrading = false);
    }
  }

  String? _extractHash(Map<String, dynamic> receipt) {
    for (final key in ['hash', 'tx_id']) {
      final value = receipt[key];
      if (value is String && value.trim().isNotEmpty) {
        return value.trim();
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final statusAsync = ref.watch(taggedKeyStatusProvider);
    final ownsStationAsync = ref.watch(pqUpgradeOwnsStationProvider);
    final ownsStation = ownsStationAsync.asData?.value;

    return Scaffold(
      appBar: AppBar(title: const Text('Post-quantum signing')),
      body: ResponsiveListView(
        maxContentWidth: 720,
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: statusAsync.when(
              loading: () => const Center(
                child: Padding(
                  padding: EdgeInsets.all(24),
                  child: CircularProgressIndicator(),
                ),
              ),
              error: (err, _) => SafetyNotice(
                key: const Key('pq-status-error'),
                title: 'Could not read post-quantum status',
                body: err is Failure ? err.message : err.toString(),
                tone: SafetyTone.caution,
                children: [
                  TextButton(
                    onPressed: () => ref.invalidate(taggedKeyStatusProvider),
                    child: const Text('Retry'),
                  ),
                ],
              ),
              data: (status) {
                if (status == null) {
                  return const SafetyNotice(
                    key: Key('pq-no-wallet'),
                    title: 'No wallet on this phone',
                    body: 'Create or import a wallet before viewing post-quantum signing status.',
                  );
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _StatusCard(status: status),
                    const SizedBox(height: 16),
                    if (_submittedHash != null) ...[
                      SafetyNotice(
                        key: const Key('pq-upgrade-receipt'),
                        title: 'Upgrade submitted',
                        body: 'Submitted. Settlement has not been verified. Once included in a block, all transfers from this wallet will automatically sign with hybrid post-quantum keys.',
                        children: [
                          if (RegExp(r'^(?:0x)?[0-9a-fA-F]{64}$')
                              .hasMatch(_submittedHash!))
                            TxReferenceLink(hash: _submittedHash!)
                          else
                            Text('Reference: $_submittedHash'),
                        ],
                      ),
                      const SizedBox(height: 16),
                    ],
                    if ((status.upgraded || status.classicalDisabled) &&
                        status.activeSuite == null)
                      const SafetyNotice(
                        title: 'Update required',
                        body: 'This app does not support the registered signing mode.',
                        tone: SafetyTone.caution,
                      )
                    else if (status.upgraded || status.classicalDisabled)
                      const SafetyNotice(
                        key: Key('pq-upgraded-notice'),
                        title: 'Post-quantum hybrid signing is active',
                        body: 'Classical Ed25519-only spends are permanently disabled for this account. Every transfer from this phone signs with both Ed25519 and ML-DSA. Both keys come from your one recovery phrase, so keep it safe.',
                      )
                    else if (_submittedHash == null &&
                        !status.featureActiveAtNextHeight)
                      SafetyNotice(
                        key: const Key('pq-inactive-notice'),
                        title: 'Not active on this network yet',
                        body:
                            'Post-quantum account upgrades are not active at block height ${status.nextHeight} yet. Your wallet continues using classical Ed25519 signing until upgrades activate.',
                      )
                    else if (_submittedHash == null &&
                        ownsStationAsync.isLoading &&
                        !_upgrading)
                      const SafetyNotice(
                        key: Key('pq-station-checking'),
                        title: 'One moment',
                        body: pqUpgradeStationCheckingNotice,
                      )
                    else if (_submittedHash == null)
                      PqUpgradeNotices(
                        ownsStation: ownsStation,
                        onCheckAgain: () =>
                            ref.invalidate(pqUpgradeOwnsStationProvider),
                        busy: _upgrading,
                        onUpgrade: () => _upgrade(status),
                      ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _StatusCard extends StatelessWidget {
  const _StatusCard({required this.status});

  final TaggedKeyStatus status;

  @override
  Widget build(BuildContext context) {
    final activeSuite = status.activeSuite;
    final modeText = activeSuite != null
        ? 'Hybrid post-quantum (${hybridSuiteDisplayName(activeSuite)})'
        : status.upgraded || status.classicalDisabled
        ? 'Unsupported signing mode'
        : 'Classical Ed25519';

    return Card(
      key: const Key('pq-status-card'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Current signing mode',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Text(modeText, style: Theme.of(context).textTheme.bodyLarge),
            const SizedBox(height: 8),
            Text('Account: ${KeyManager.maskAddress(status.address)}'),
            if (status.keyId != null && status.keyId!.isNotEmpty)
              Text('Key ID: ${KeyManager.maskAddress(status.keyId!)}'),
            if (status.upgraded) Text('Generation: ${status.generation}'),
          ],
        ),
      ),
    );
  }
}
