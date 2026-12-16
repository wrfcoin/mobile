import 'package:flutter/material.dart';

import '../../../../core/network/app_network.dart';
import '../../../../core/theme/app_theme.dart';

class TransactionHistoryUnavailableCard extends StatelessWidget {
  const TransactionHistoryUnavailableCard({super.key});

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          const Icon(Icons.info_outline, color: AppColors.primary),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              'Transaction history is not available on '
              '${AppNetwork.active.theNameInText} yet',
              style: const TextStyle(color: AppColors.textSecondary),
            ),
          ),
        ],
      ),
    ),
  );
}
