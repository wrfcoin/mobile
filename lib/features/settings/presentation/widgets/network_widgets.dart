import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/network/app_network.dart';
import '../../../../core/network/network_preferences.dart';
import '../../../collector/presentation/providers/collector_provider.dart';

const Color _mainnetGreen = Color(0xFF10B981);
const Color _testnetAmber = Color(0xFFF59E0B);

/// "Mainnet" (green) or "Testnet" (amber): which network every balance,
/// send and station action on this screen belongs to.
class NetworkBadge extends StatelessWidget {
  const NetworkBadge({super.key, this.profile});

  /// Defaults to the active network.
  final NetworkProfile? profile;

  @override
  Widget build(BuildContext context) {
    final p = profile ?? AppNetwork.active;
    final color = p.isMainnet ? _mainnetGreen : _testnetAmber;
    return Semantics(
      label: 'Network: ${p.label}',
      excludeSemantics: true,
      child: Container(
        key: const Key('network-badge'),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.16),
          border: Border.all(color: color.withValues(alpha: 0.5)),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
            const SizedBox(width: 6),
            Text(
              p.label,
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// What a switch does once the user confirms: stop station collection (a
/// station registered on one network is not registered on the other), save
/// the choice, then close the app so the next start builds every client and
/// signer for the new network.
typedef NetworkSwitchAction = Future<void> Function(WrfNetwork network);

/// Settings > Network: the networks this build can use, the active one
/// marked. Picking the other asks first, then runs [onSwitch].
class NetworkSettingsCard extends ConsumerWidget {
  const NetworkSettingsCard({super.key, this.onSwitch, this.catalog});

  /// Defaults to [switchNetworkAndClose].
  final NetworkSwitchAction? onSwitch;

  /// Defaults to this build's catalog.
  final NetworkCatalog? catalog;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final networks = (catalog ?? AppNetwork.catalog).selectable;
    final active = AppNetwork.active;
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          children: [
            for (final p in networks)
              ListTile(
                key: Key('network-option-${p.networkId}'),
                leading: Icon(
                  p.network == active.network
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                ),
                title: Text(p.isMainnet ? 'WRFCoin Mainnet' : 'WRFCoin Testnet'),
                subtitle: Text(
                  p.isMainnet
                      ? 'Chain ${p.chainId}. Real network: coins come only from rewards.'
                      : 'Chain ${p.chainId}. Test network: coins have no value and it may be reset.',
                ),
                trailing: p.network == active.network
                    ? NetworkBadge(profile: p)
                    : null,
                selected: p.network == active.network,
                selectedColor: Theme.of(context).colorScheme.onSurface,
                onTap: p.network == active.network
                    ? null
                    : () => _confirm(context, ref, p),
              ),
            if (networks.length < 2)
              const ListTile(
                key: Key('network-only-testnet'),
                leading: Icon(Icons.info_outline),
                title: Text('Mainnet is not available in this version yet.'),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _confirm(
    BuildContext context,
    WidgetRef ref,
    NetworkProfile target,
  ) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Switch to ${target.label}?'),
        content: Text(
          'The app closes; open it again to use ${target.label}. '
          'Your wallet and recovery phrase stay the same, but balances, '
          'history and stations are separate on each network. '
          'Phone weather collection stops; turn it on again after you '
          'register your station on ${target.label}.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('network-switch-confirm'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text('Switch to ${target.label}'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final action = onSwitch ?? (n) => switchNetworkAndClose(ref, n);
    await action(target.network);
  }
}

/// The default switch: stop collection, save the choice, close the app.
Future<void> switchNetworkAndClose(WidgetRef ref, WrfNetwork network) async {
  final collector = ref.read(collectorProvider);
  if (collector.isCollecting) {
    await ref.read(collectorProvider.notifier).stopCollecting();
  }
  await NetworkPreferences.saveChoice(network);
  await SystemNavigator.pop();
}
