import 'package:flutter/material.dart';

import '../../../../core/network/app_network.dart';
import '../../../../services/crypto/pressure_profile.dart';

/// Display verified numbers only. No automatic persistence or sharing.
class PressureReceiptCard extends StatelessWidget {
  const PressureReceiptCard({
    super.key,
    required this.receipt,
    required this.commitId,
  });

  final PressureWorkReceipt receipt;
  final String? commitId;

  @override
  Widget build(BuildContext context) {
    final network = AppNetwork.active;
    if (!network.isMainnet ||
        network.chainId != '111' ||
        receipt.commitId != commitId) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final rows = [
      ('Reported', receipt.pressurePa / 100),
      ('+100 m', receipt.microPa[0] / 1e8),
      ('+500 m', receipt.microPa[1] / 1e8),
      ('+1,000 m', receipt.microPa[2] / 1e8),
    ];
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 620),
        child: Card(
          margin: const EdgeInsets.only(bottom: 16),
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.verified_outlined, color: colors.primary),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Verified pressure profile',
                        style: theme.textTheme.titleMedium,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  'Mainnet · Latest sync in this session',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 16),
                const Text(
                  'Estimated pressure above your reading, assuming dry air at 15 °C.',
                ),
                const SizedBox(height: 14),
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final (label, pressure) in rows)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 6),
                            child: Wrap(
                              alignment: WrapAlignment.spaceBetween,
                              spacing: 10,
                              runSpacing: 2,
                              children: [
                                Text(label),
                                Text(
                                  '${pressure.toStringAsFixed(2)} hPa',
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  'Result ${receipt.workHash.substring(0, 12)}…',
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: 4),
                const Text(
                  'This phone checked the worker signature and recalculated the profile. Check the chain separately for a finalized payment.',
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
