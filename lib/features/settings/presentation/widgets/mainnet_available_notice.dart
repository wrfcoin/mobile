import 'package:flutter/material.dart';

/// Told once to someone who used the app before mainnet existed. Returns true
/// when they want to see the network setting. Nothing is switched here.
Future<bool> showMainnetAvailableNotice(BuildContext context) async =>
    await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        key: const Key('mainnet-available-notice'),
        scrollable: true,
        title: const Text('WRFCoin Mainnet is available'),
        content: const Text(
          'You are still on Testnet, and your wallet, test coins and station '
          'there are unchanged.\n\n'
          'Mainnet is a separate network. Your balance there starts at zero, '
          'test coins stay on Testnet, and you need to register your station '
          'again.\n\n'
          'You can switch whenever you like in Settings, under Network.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('See networks'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Stay on Testnet'),
          ),
        ],
      ),
    ) ??
    false;
