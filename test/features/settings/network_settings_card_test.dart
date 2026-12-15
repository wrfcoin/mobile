import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wrfcoin_mobile/core/network/app_network.dart';
import 'package:wrfcoin_mobile/features/settings/presentation/widgets/network_widgets.dart';
import 'package:wrfcoin_mobile/features/wallet/presentation/widgets/testnet_notice.dart';

const _testnet = NetworkProfile(
  network: WrfNetwork.testnet,
  chainId: '888',
  apiBaseUrl: 'https://testnet.example.org/api',
);
const _mainnet = NetworkProfile(
  network: WrfNetwork.mainnet,
  chainId: '001',
  apiBaseUrl: 'https://mainnet.example.org/api',
);
const _both = NetworkCatalog(
  testnet: _testnet,
  mainnet: _mainnet,
  defaultNetwork: WrfNetwork.testnet,
);

Widget _host(Widget child) => ProviderScope(
      child: MaterialApp(home: Scaffold(body: SingleChildScrollView(child: child))),
    );

void main() {
  tearDown(AppNetwork.debugReset);

  testWidgets('lists both networks, marks the active one, and switches only after confirming', (tester) async {
    AppNetwork.debugOverride(_both, saved: 'testnet');
    final switched = <WrfNetwork>[];
    await tester.pumpWidget(_host(NetworkSettingsCard(onSwitch: (n) async => switched.add(n))));

    expect(find.text('WRFCoin Mainnet'), findsOneWidget);
    expect(find.text('WRFCoin Testnet'), findsOneWidget);
    expect(find.byKey(const Key('network-badge')), findsOneWidget);
    expect(find.textContaining('Chain 001'), findsOneWidget);

    // Tapping the active network does nothing.
    await tester.tap(find.byKey(const Key('network-option-testnet')));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);

    // Cancel keeps the network.
    await tester.tap(find.byKey(const Key('network-option-mainnet')));
    await tester.pumpAndSettle();
    expect(find.text('Switch to Mainnet?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(switched, isEmpty);

    // Confirm switches.
    await tester.tap(find.byKey(const Key('network-option-mainnet')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('network-switch-confirm')));
    await tester.pumpAndSettle();
    expect(switched, [WrfNetwork.mainnet]);
  });

  testWidgets('a build without mainnet says so and offers no switch', (tester) async {
    AppNetwork.debugOverride(
      const NetworkCatalog(testnet: _testnet, mainnet: null, defaultNetwork: WrfNetwork.testnet),
    );
    await tester.pumpWidget(_host(const NetworkSettingsCard()));
    expect(find.text('WRFCoin Mainnet'), findsNothing);
    expect(find.byKey(const Key('network-only-testnet')), findsOneWidget);
  });

  testWidgets('the badge names the active network', (tester) async {
    AppNetwork.debugOverride(_both, saved: 'mainnet');
    await tester.pumpWidget(_host(const NetworkBadge()));
    expect(find.text('Mainnet'), findsOneWidget);
    expect(find.bySemanticsLabel('Network: Mainnet'), findsOneWidget);
  });

  testWidgets('the testnet notice is not shown on mainnet', (tester) async {
    AppNetwork.debugOverride(_both, saved: 'mainnet');
    await tester.pumpWidget(_host(const TestnetNotice()));
    expect(find.textContaining('This is a test network'), findsNothing);
  });
}
