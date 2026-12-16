import 'package:flutter/material.dart';

import '../../domain/pq_upgrade_notice.dart';
import 'safety_notice.dart';

/// The notices shown before a post-quantum account upgrade, with the ticks
/// the person must give before [onUpgrade] can run.
///
/// The upgrade is offered only when [ownsStation] is false. When it is true, or
/// unknown (`null`), the panel says why the upgrade waits and has no ticks and
/// no upgrade button.
///
/// Otherwise every account sees what the upgrade does, the station notice, the
/// send-allowlist notice and the node-bond notice. The last two each need a
/// tick, and the upgrade button stays disabled until both are given. A screen
/// that uses this panel then calls `WalletRemoteDataSource.
/// submitTaggedKeyUpgrade` with every acknowledgement set to true.
class PqUpgradeNotices extends StatefulWidget {
  const PqUpgradeNotices({
    super.key,
    required this.ownsStation,
    required this.onUpgrade,
    this.onCheckAgain,
    this.busy = false,
  });

  /// Whether the account owns a weather station; `null` when unknown.
  final bool? ownsStation;

  /// Runs the upgrade. Called only after every required tick.
  final VoidCallback onUpgrade;

  /// Repeats the station check, offered when its answer is unknown.
  final VoidCallback? onCheckAgain;

  /// Disables the button while an upgrade is being sent.
  final bool busy;

  static const allowlistTickKey = Key('pq-upgrade-allowlist-tick');
  static const nodeBondTickKey = Key('pq-upgrade-node-bond-tick');
  static const upgradeButtonKey = Key('pq-upgrade-button');

  @override
  State<PqUpgradeNotices> createState() => _PqUpgradeNoticesState();
}

class _PqUpgradeNoticesState extends State<PqUpgradeNotices> {
  bool _allowlistAck = false;
  bool _nodeBondAck = false;

  bool get _ready => _allowlistAck && _nodeBondAck;

  Widget _tick({
    required Key key,
    required String label,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) => Material(
    // The notice box paints its own background; the tick needs a Material
    // of its own for its ink.
    type: MaterialType.transparency,
    child: CheckboxListTile(
      key: key,
      value: value,
      onChanged: widget.busy ? null : (v) => onChanged(v ?? false),
      title: Text(label),
      controlAffinity: ListTileControlAffinity.leading,
      contentPadding: EdgeInsets.zero,
      dense: true,
    ),
  );

  @override
  Widget build(BuildContext context) {
    if (widget.ownsStation == true) {
      return const SafetyNotice(
        title: pqUpgradeStationOwnerTitle,
        body: pqUpgradeStationOwnerNotice,
        tone: SafetyTone.caution,
      );
    }
    if (widget.ownsStation == null) {
      return SafetyNotice(
        title: pqUpgradeStationUnknownTitle,
        body: pqUpgradeStationUnknownNotice,
        tone: SafetyTone.caution,
        children: [
          if (widget.onCheckAgain != null)
            TextButton(
              // The theme's button green is hard to read on the notice colour.
              style: TextButton.styleFrom(
                foregroundColor: Theme.of(context).colorScheme.onSurface,
              ),
              onPressed: widget.onCheckAgain,
              child: const Text('Check again'),
            ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SafetyNotice(
          title: pqUpgradeWhatItDoesTitle,
          body: pqUpgradeWhatItDoesNotice,
          tone: SafetyTone.caution,
        ),
        const SizedBox(height: 12),
        const SafetyNotice(title: 'Stations', body: pqUpgradeStationNotice),
        const SizedBox(height: 12),
        SafetyNotice(
          title: pqUpgradeAllowlistTitle,
          body: pqUpgradeAllowlistNotice,
          tone: SafetyTone.caution,
          children: [
            _tick(
              key: PqUpgradeNotices.allowlistTickKey,
              label: pqUpgradeAllowlistConfirmLabel,
              value: _allowlistAck,
              onChanged: (v) => setState(() => _allowlistAck = v),
            ),
          ],
        ),
        const SizedBox(height: 12),
        SafetyNotice(
          title: pqUpgradeNodeBondTitle,
          body: pqUpgradeNodeBondNotice,
          tone: SafetyTone.caution,
          children: [
            _tick(
              key: PqUpgradeNotices.nodeBondTickKey,
              label: pqUpgradeNodeBondConfirmLabel,
              value: _nodeBondAck,
              onChanged: (v) => setState(() => _nodeBondAck = v),
            ),
          ],
        ),
        const SizedBox(height: 16),
        FilledButton(
          key: PqUpgradeNotices.upgradeButtonKey,
          onPressed: _ready && !widget.busy ? widget.onUpgrade : null,
          child: const Text('Upgrade to post-quantum signing'),
        ),
      ],
    );
  }
}
