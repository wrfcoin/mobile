import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wrfcoin_mobile/core/errors/failures.dart';
import 'package:wrfcoin_mobile/core/network/app_network.dart';
import 'package:wrfcoin_mobile/core/network/network_preferences.dart';
import 'package:wrfcoin_mobile/core/routing/app_router.dart';
import 'package:wrfcoin_mobile/features/faucet/data/datasources/faucet_remote_datasource.dart';
import 'package:wrfcoin_mobile/features/faucet/data/repositories/faucet_repository.dart';
import 'package:wrfcoin_mobile/features/faucet/presentation/screens/faucet_screen.dart';
import 'package:wrfcoin_mobile/features/wallet/presentation/screens/wallet_screen.dart';
import 'package:wrfcoin_mobile/services/storage/local_db.dart';

import '../../test_helpers/app_harness.dart';
import '../../test_helpers/signing_networks.dart';

/// Test coins exist on testnet only, so mainnet offers no way to ask for them.
void main() {
  late AppDatabase db;
  late List<String> faucetRequests;

  setUp(() {
    db = createTestDatabase();
    faucetRequests = <String>[];
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  tearDown(() async {
    AppNetwork.debugReset();
    await db.close();
  });

  FaucetRemoteDataSource recordingSource() {
    final dio = Dio(BaseOptions(baseUrl: 'http://faucet.invalid/api'));
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          faucetRequests.add(options.path);
          handler.resolve(
            Response(
              requestOptions: options,
              statusCode: 200,
              data: {'challengeId': 'c1', 'question': 'What is 1 + 1?'},
            ),
          );
        },
      ),
    );
    return FaucetRemoteDataSource(dio);
  }

  Future<GoRouter> pumpApp(WidgetTester tester) async {
    await tester.pumpWidget(
      await buildTestApp(
        db: db,
        signedIn: true,
        extraOverrides: [
          faucetRemoteDataSourceProvider.overrideWithValue(recordingSource()),
        ],
      ),
    );
    await pumpFrames(tester);
    return ProviderScope.containerOf(
      tester.element(find.byType(Router<Object>).first),
    ).read(appRouterProvider);
  }

  final receive = find.text('Receive', skipOffstage: false);
  final faucetEntry = find.text('Get Testnet Tokens', skipOffstage: false);
  final request = find.text('Request Testnet Tokens');
  final testnetOnly = find.byKey(const Key('faucet-testnet-only'));

  testWidgets('testnet: the wallet offers test tokens and the faucet opens', (
    tester,
  ) async {
    AppNetwork.debugOverride(signingNetworks, saved: 'testnet');
    final router = await pumpApp(tester);
    router.go('/wallet');
    await pumpUntilFound(tester, receive);
    expect(faucetEntry, findsOneWidget);

    router.go('/wallet/faucet');
    await pumpUntilFound(tester, request);
    expect(testnetOnly, findsNothing);
    await tester.tap(request);
    await pumpFrames(tester);
    // Control: the recorder sees a faucet request when there is one.
    expect(faucetRequests, ['/onboarding/faucet/challenge']);
  });

  testWidgets('mainnet: the wallet offers no test tokens', (tester) async {
    AppNetwork.debugOverride(signingNetworks, saved: 'mainnet');
    final router = await pumpApp(tester);
    router.go('/wallet');
    await pumpUntilFound(tester, receive);
    expect(faucetEntry, findsNothing);
  });

  testWidgets('mainnet: an old faucet link explains and asks for nothing', (
    tester,
  ) async {
    AppNetwork.debugOverride(signingNetworks, saved: 'mainnet');
    final router = await pumpApp(tester);
    router.go('/wallet/faucet');
    await pumpUntilFound(tester, testnetOnly);
    await pumpFrames(tester);

    expect(find.text('The faucet is on Testnet only'), findsOneWidget);
    expect(request, findsNothing);
    expect(find.byType(TextField), findsNothing);

    await tester.tap(find.byKey(const Key('faucet-back-to-wallet')));
    await pumpUntilFound(tester, receive);
    expect(
      router.routerDelegate.currentConfiguration.uri.path,
      '/wallet',
    );
    expect(faucetRequests, isEmpty);
  });

  testWidgets('the saved choice wins over the build default', (tester) async {
    SharedPreferences.setMockInitialValues({
      NetworkPreferences.prefsKey: 'mainnet',
    });
    AppNetwork.debugOverride(signingNetworks); // default: testnet
    await NetworkPreferences.load();
    final router = await pumpApp(tester);
    router.go('/wallet');
    await pumpUntilFound(tester, receive);
    expect(faucetEntry, findsNothing);
  });

  testWidgets('a network change is followed on the next build', (tester) async {
    AppNetwork.debugOverride(signingNetworks, saved: 'testnet');
    final router = await pumpApp(tester);
    router.go('/wallet');
    await pumpUntilFound(tester, faucetEntry);

    // Nothing may be captured once per process: the same running app shows
    // the other network's wallet and faucet pages when it is selected.
    AppNetwork.activate('mainnet');
    tester.element(find.byType(WalletScreen)).markNeedsBuild();
    await pumpFrames(tester);
    expect(faucetEntry, findsNothing);
    router.go('/wallet/faucet');
    await pumpUntilFound(tester, testnetOnly);

    AppNetwork.activate('testnet');
    tester.element(find.byType(FaucetScreen)).markNeedsBuild();
    await pumpUntilFound(tester, request);
    expect(testnetOnly, findsNothing);
  });

  test('mainnet: the repository sends nothing, whoever calls it', () async {
    AppNetwork.debugOverride(signingNetworks, saved: 'mainnet');
    final repository = FaucetRepository(recordingSource());
    final challenge = await repository.requestChallenge();
    final claim = await repository.claim(
      walletAddress: '0x1111111111111111111111111111111111111111',
      challengeId: 'c1',
      answer: 2,
    );
    expect(challenge.getLeft().toNullable(), isA<NotAvailableFailure>());
    expect(claim.getLeft().toNullable(), isA<NotAvailableFailure>());
    expect(faucetRequests, isEmpty);
  });
}
