import 'package:flutter/material.dart';

import '../../domain/pq_upgrade_notice.dart';
import 'safety_notice.dart';

/// The notices shown before a post-quantum account upgrade, with the ticks
/// the person must give before [onUpgrade] can run.
///
/// Every account sees the station notice, the send-allowlist notice and the
/// node-bond notice. The allowlist and node-bond notices each need a tick.
/// When [ownsStation] is true, or unknown (`null`), the station-owner notice
/// and its tick replace the plain station notice.
///
/// The upgrade button stays disabled until every required tick is given. A
/// screen that uses this panel then calls
/// `WalletRemoteDataSource.submitTaggedKeyUpgrade` with every acknowledgement
/// set to true.
class PqUpgradeNotices extends StatefulWidget {
  const PqUpgradeNotices({
    super.key,
    required this.ownsStation,
    required this.onUpgrade,
    this.busy = false,
  });

  /// Whether the account owns a weather station; `null` when unknown.
  final bool? ownsStation;

  /// Runs the upgrade. Called only after every required tick.
  final VoidCallback onUpgrade;

  /// Disables the button while an upgrade is being sent.
  final bool busy;

  static const stationTickKey = Key('pq-upgrade-station-tick');
  static const allowlistTickKey = Key('pq-upgrade-allowlist-tick');
  static const nodeBondTickKey = Key('pq-upgrade-node-bond-tick');
  static const upgradeButtonKey = Key('pq-upgrade-button');

  @override
  State<PqUpgradeNotices> createState() => _PqUpgradeNoticesState();
}

class _PqUpgradeNoticesState extends State<PqUpgradeNotices> {
  bool _stationAck = false;
  bool _allowlistAck = false;
  bool _nodeBondAck = false;

  bool get _needsStationTick => widget.ownsStation != false;

  bool get _ready =>
      (!_needsStationTick || _stationAck) && _allowlistAck && _nodeBondAck;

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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_needsStationTick)
          SafetyNotice(
            title: widget.ownsStation == true
                ? pqUpgradeStationOwnerTitle
                : 'Station owners, please wait',
            body: widget.ownsStation == true
                ? pqUpgradeStationOwnerNotice
                : pqUpgradeStationUnknownNotice,
            tone: SafetyTone.caution,
            children: [
              _tick(
                key: PqUpgradeNotices.stationTickKey,
                label: pqUpgradeStationConfirmLabel,
                value: _stationAck,
                onChanged: (v) => setState(() => _stationAck = v),
              ),
            ],
          )
        else
          const SafetyNotice(body: pqUpgradeStationNotice, title: 'Stations'),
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
