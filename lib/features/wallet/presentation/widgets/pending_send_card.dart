import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/network/app_network.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/utils/wrf_units.dart';
import '../../data/models/pending_send.dart';
import '../providers/pending_send_provider.dart';
import 'tx_reference_link.dart';

String _short(String address) => address.length <= 16
    ? address
    : '${address.substring(0, 8)}…${address.substring(address.length - 6)}';

/// Wallet history can report inclusion, but cannot establish finality.
class PendingSendCard extends ConsumerWidget {
  const PendingSendCard({super.key, this.onSendScreen = false});

  /// On Send the row also explains why the button is off.
  final bool onSendScreen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pending = ref.watch(pendingSendProvider);
    final send = pending.send;
    if (send == null) return const SizedBox.shrink();

    final amount = wrfBaseUnitsToDisplay(send.amountBaseUnits);
    final what = '${amount ?? send.amountBaseUnits} WRF to ${_short(send.to)}';
    final notifier = ref.read(pendingSendProvider.notifier);
    final hash = send.hash;
    final showReceipt =
        send.phase == PendingSendPhase.included &&
        hash != null &&
        RegExp(r'^(?:0x)?[0-9a-fA-F]{64}$').hasMatch(hash) &&
        websiteTxPage(hash) != null;
    final (:title, :body, :icon, :color) = switch (send.phase) {
      PendingSendPhase.included => (
        title: 'Send included',
        body:
            '${AppNetwork.active.label} history reported $what in block ${send.blockHeight}. '
            'Finality unverified. Do not resend.',
        icon: Icons.info_outline,
        color: Theme.of(context).colorScheme.primary,
      ),
      PendingSendPhase.nonceUsedUnmatched => (
        title: 'Check this send',
        body:
            'Another transaction may have used the same number as this send of '
            '$what. Check Recent Transactions and your balance. Do not resend.',
        icon: Icons.help_outline,
        color: AppColors.warning,
      ),
      _ when pending.overdue => (
        title: 'Send status unknown',
        body:
            'The wait ended, but this send of $what may still go through. '
            'Check Recent Transactions and your balance. Do not resend.',
        icon: Icons.schedule,
        color: AppColors.warning,
      ),
      PendingSendPhase.outcomeUnknown => (
        title: 'Send status unknown',
        body:
            'The network gave no clear answer. This send of $what may have '
            'gone through. Do not resend.',
        icon: Icons.help_outline,
        color: AppColors.warning,
      ),
      PendingSendPhase.sending => (
        title: 'Sending transaction',
        body: 'Submitting $what. Do not resend.',
        icon: Icons.hourglass_top,
        color: AppColors.warning,
      ),
      PendingSendPhase.submitted => (
        title: 'Transaction pending',
        body: 'Submitted $what. Waiting for block inclusion. Do not resend.',
        icon: Icons.hourglass_top,
        color: AppColors.warning,
      ),
    };

    return Semantics(
      liveRegion: true,
      container: true,
      child: Container(
        key: const Key('pending-send-card'),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: color.withValues(alpha: 0.45)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: color),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 4),
                  Text(body),
                  if (showReceipt) ...[
                    const SizedBox(height: 8),
                    TxReferenceLink(hash: hash, included: true),
                  ],
                  if (onSendScreen && pending.blocksSend) ...[
                    const SizedBox(height: 8),
                    const Text(
                      'Send is temporarily disabled while the wallet checks.',
                      key: Key('pending-send-blocks-send'),
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ],
                  if (pending.checkFailed) ...[
                    const SizedBox(height: 8),
                    const Text(
                      "Can't read this send's status right now, so it may "
                      'already have changed. Tap Check now to try again.',
                      key: Key('pending-send-check-failed'),
                    ),
                  ],
                  Wrap(
                    spacing: 8,
                    children: [
                      if (send.phase != PendingSendPhase.included)
                        TextButton(
                          key: const Key('pending-send-check-now'),
                          onPressed: pending.checking ? null : notifier.check,
                          child: Text(
                            pending.checking ? 'Checking…' : 'Check now',
                          ),
                        ),
                      if (!pending.blocksSend)
                        TextButton(
                          key: const Key('pending-send-dismiss'),
                          onPressed: notifier.dismiss,
                          child: const Text('Dismiss'),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
