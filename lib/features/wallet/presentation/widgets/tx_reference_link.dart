import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/network/web_origin.dart';
import '../../../../core/theme/app_theme.dart';

/// The website's page for one transaction. Before the next block it says the
/// transaction is waiting (or not found yet) and looks again by itself.
Uri? websiteTxPage(String hash) =>
    activeWebOrigin?.replace(pathSegments: ['explore', 'tx', hash]);

/// A sent transaction's reference that opens its page on wrfcoin.com, so
/// nobody has to paste it into Explore. Long-press still selects the text.
class TxReferenceLink extends StatelessWidget {
  const TxReferenceLink({
    super.key,
    required this.hash,
    this.included = false,
    this.launch = launchUrl,
  });

  final String hash;
  final bool included;

  /// [launchUrl], replaced in tests.
  final Future<bool> Function(Uri url, {LaunchMode mode}) launch;

  Future<void> _open(BuildContext context, Uri url) async {
    for (final mode in const [
      LaunchMode.inAppBrowserView,
      LaunchMode.externalApplication,
    ]) {
      try {
        if (await launch(url, mode: mode)) return;
      } catch (_) {
        // A platform exception can contain the full transaction URL.
        debugPrint('Transaction page did not open (${mode.name}).');
      }
    }
    if (context.mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text("Couldn't open the transaction page.")),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final page = websiteTxPage(hash);
    if (page == null) {
      return SelectableText(hash, key: const Key('tx-reference-link'));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          link: true,
          child: SelectableText(
            hash,
            key: const Key('tx-reference-link'),
            onTap: () => _open(context, page),
            style: const TextStyle(
              color: AppColors.primary,
              decoration: TextDecoration.underline,
              decorationColor: AppColors.primary,
            ),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          included
              ? 'Tap to check the block on ${page.host}. This shares the transaction ID with the explorer.'
              : 'Tap to see it on ${page.host}. It can take about a minute to show in a block.',
          key: const Key('tx-reference-note'),
          style: const TextStyle(color: AppColors.textSecondary, fontSize: 12),
        ),
      ],
    );
  }
}
