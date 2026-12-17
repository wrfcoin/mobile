import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wrfcoin_mobile/core/network/app_network.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:wrfcoin_mobile/core/localization/app_localizations.dart';
import 'package:wrfcoin_mobile/core/preferences/app_preferences.dart';
import 'package:wrfcoin_mobile/features/settings/presentation/screens/privacy_center_screen.dart';

import '../../../../test_helpers/fakes.dart';
import '../../../../test_helpers/signing_networks.dart';

void main() {
  for (final network in ['testnet', 'mainnet']) {
    testWidgets('shows and copies $network policy links', (tester) async {
      AppNetwork.debugOverride(signingNetworks, saved: network);
      addTearDown(AppNetwork.debugReset);
      final copied = <String>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add(call.arguments['text'] as String);
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appPreferencesStoreProvider.overrideWithValue(
              TestAppPreferencesStore(const AppPreferences()),
            ),
          ],
          child: MaterialApp(
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: const PrivacyCenterScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      for (final page in ['privacy', 'terms']) {
        final url = 'https://$network.wrfcoin.com/$page';
        final subtitle = find.text(url);
        await tester.scrollUntilVisible(subtitle, 240, maxScrolls: 6);
        await tester.ensureVisible(subtitle);
        await tester.tap(subtitle);
        await tester.pumpAndSettle();
        expect(copied.last, url);
        await tester.pump(const Duration(seconds: 10));
        await tester.pumpAndSettle();
      }
    });
  }

  testWidgets('privacy center renders consent categories and status', (
    tester,
  ) async {
    final store = TestAppPreferencesStore(
      const AppPreferences(
        consent: ConsentSettings(
          sensorCollection: true,
          preciseLocation: false,
          imageryUpload: true,
        ),
      ),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [appPreferencesStoreProvider.overrideWithValue(store)],
        child: MaterialApp(
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: const PrivacyCenterScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Sensor readings'), findsOneWidget);
    expect(find.text('Approximate location'), findsOneWidget);
    expect(find.text('Imagery uploads'), findsOneWidget);
    expect(find.text('Status: On'), findsNWidgets(2));
    expect(find.text('Status: Off'), findsOneWidget);

    await tester.scrollUntilVisible(find.text('Retention Summary'), 300);
    expect(find.text('Retention Summary'), findsOneWidget);
    expect(find.text('Privacy Policy'), findsOneWidget);
  });
}
