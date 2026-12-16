import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wrfcoin_mobile/core/errors/dio_error_mapper.dart';
import 'package:wrfcoin_mobile/core/feature_flags/feature_flags.dart';
import 'package:wrfcoin_mobile/core/network/app_network.dart';
import 'package:wrfcoin_mobile/features/collector/data/services/mobile_station_status_service.dart';
import 'package:wrfcoin_mobile/features/collector/data/services/station_registrar_service.dart';
import 'package:wrfcoin_mobile/core/preferences/app_preferences.dart';
import 'package:wrfcoin_mobile/features/collector/presentation/screens/pws_dashboard_screen.dart';
import 'package:wrfcoin_mobile/features/wallet/data/models/wallet_model.dart';
import 'package:wrfcoin_mobile/features/wallet/presentation/providers/wallet_provider.dart';
import 'package:wrfcoin_mobile/services/api/api_client.dart';
import 'package:wrfcoin_mobile/features/competitions/data/repositories/competition_repository.dart';
import 'package:wrfcoin_mobile/features/competitions/presentation/screens/competitions_screen.dart';
import 'package:wrfcoin_mobile/features/forecast_check/data/repositories/forecast_check_repository.dart';
import 'package:wrfcoin_mobile/features/forecast_check/presentation/screens/forecast_check_screen.dart';
import 'package:wrfcoin_mobile/features/gamification/data/models/role_earnings_model.dart';
import 'package:wrfcoin_mobile/features/governance/data/repositories/governance_repository_impl.dart';
import 'package:wrfcoin_mobile/features/governance/presentation/screens/proposal_list_screen.dart';
import 'package:wrfcoin_mobile/features/governance/presentation/widgets/voting_closed_notice.dart';
import 'package:wrfcoin_mobile/features/network_nodes/data/repositories/network_nodes_repository.dart';
import 'package:wrfcoin_mobile/features/network_nodes/presentation/screens/network_nodes_screen.dart';
import 'package:wrfcoin_mobile/features/onboarding/presentation/screens/onboarding_tour_screen.dart';
import 'package:wrfcoin_mobile/features/social/proof_card_link.dart';
import 'package:wrfcoin_mobile/features/wallet/presentation/widgets/transaction_history_unavailable_card.dart';
import 'package:wrfcoin_mobile/features/weather/presentation/screens/forecast_dashboard.dart';

import '../../features/competitions/competition_fixtures.dart';
import '../../features/forecast_check/forecast_check_fixtures.dart';
import '../../features/governance/fixtures/advisory_api.dart';
import '../../features/network_nodes/network_nodes_fixtures.dart';
import '../../test_helpers/fakes.dart';
import '../../test_helpers/signing_networks.dart';
import '../../test_helpers/stub_http_adapter.dart';

/// Text that names the network names the one the app is on.
void main() {
  tearDown(AppNetwork.debugReset);

  Future<void> pump(WidgetTester tester, Widget child) async {
    tester.view.physicalSize = const Size(1000, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          governanceRepositoryProvider.overrideWithValue(
            GovernanceRepository(
              FakeAdvisoryApi([welcomeProposalJson()]).dio(),
            ),
          ),
          forecastCheckRepositoryProvider.overrideWithValue(
            ForecastCheckRepository(
              stubDio(StubHttpAdapter((_) => (200, loadedSummary))),
            ),
          ),
          networkNodesRepositoryProvider.overrideWithValue(
            NetworkNodesRepository(
              // The server's own network name is data, not the app's wording.
              stubDio(
                StubHttpAdapter(
                  (_) => (200, {...loadedNodes, 'chain': <String, Object?>{}}),
                ),
              ),
            ),
          ),
          competitionRepositoryProvider.overrideWithValue(
            CompetitionRepository(
              stubDio(
                StubHttpAdapter(
                  (o) => o.path == '/competitions'
                      ? (200, loadedWeeks)
                      : (200, loadedCurrent),
                ),
              ),
            ),
          ),
        ],
        child: MaterialApp(home: child),
      ),
    );
    await tester.pumpAndSettle();
  }

  const cases = <(Widget, String, String)>[
    (
      CompetitionsScreen(),
      'if you forecast on the testnet, you are in',
      'if you forecast on Mainnet, you are in',
    ),
    (
      NetworkNodesScreen(),
      'weather readings on the WRFCoin testnet, read',
      'weather readings on WRFCoin Mainnet, read',
    ),
    (
      NetworkNodesScreen(),
      'Names come from the testnet genesis roster',
      'Names come from the Mainnet genesis roster',
    ),
    (
      ProposalListScreen(),
      'Text proposals signed by testnet wallets',
      'Text proposals signed by Mainnet wallets',
    ),
    (
      Scaffold(body: VotingClosedNotice()),
      "Voting isn't open on testnet yet",
      "Voting isn't open on Mainnet yet",
    ),
    (
      Scaffold(body: TransactionHistoryUnavailableCard()),
      'Transaction history is not available on the testnet yet',
      'Transaction history is not available on Mainnet yet',
    ),
    (
      Scaffold(body: WrfUnavailableCard()),
      'published on the testnet yet.',
      'published on Mainnet yet.',
    ),
  ];

  for (final (widget, testnetText, mainnetText) in cases) {
    testWidgets('"$mainnetText"', (tester) async {
      AppNetwork.debugOverride(signingNetworks, saved: 'testnet');
      await pump(tester, widget);
      expect(find.textContaining(testnetText), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      AppNetwork.activate('mainnet');
      await pump(tester, widget);
      expect(find.textContaining(mainnetText), findsOneWidget);
      expect(find.textContaining(testnetText), findsNothing);
    });
  }

  for (final (screen, link) in const <(Widget, String)>[
    (CompetitionsScreen(), 'Start forecasting'),
    (ForecastCheckScreen(), 'How to forecast with the kit'),
  ]) {
    testWidgets('the testnet guide ("$link") is linked on testnet only', (
      tester,
    ) async {
      AppNetwork.debugOverride(signingNetworks, saved: 'testnet');
      await pump(tester, screen);
      expect(find.text(link), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      AppNetwork.activate('mainnet');
      await pump(tester, screen);
      expect(find.text(link), findsNothing);
      expect(find.textContaining('testnet'), findsNothing);
    });
  }

  for (final (network, text) in const [
    ('testnet', 'This feature is not available on the testnet yet.'),
    ('mainnet', 'This feature is not available on Mainnet yet.'),
  ]) {
    test('a 501 without a message names $network', () {
      AppNetwork.debugOverride(signingNetworks, saved: network);
      final request = RequestOptions(path: '/x');
      final failure = DioErrorMapper.map(
        DioException(
          requestOptions: request,
          type: DioExceptionType.badResponse,
          response: Response<void>(requestOptions: request, statusCode: 501),
        ),
      );
      expect(failure.message, text);
    });
  }

  for (final (network, words) in const [
    ('testnet', 'on the WRFCoin testnet:'),
    ('mainnet', 'on WRFCoin Mainnet:'),
  ]) {
    test('a shared reading names $network', () async {
      AppNetwork.debugOverride(signingNetworks, saved: network);
      final shared = <String>[];
      await ProofCardLinkService(
        Dio()..httpClientAdapter = _NotFound(),
        shareLauncher: (text) async => shared.add(text),
      ).share('c0ffee000000000000000000000000000000000000000000000000004d2a91e7');
      expect(shared.single, contains(words));
    });
  }

  group('who can take part, and what it pays', () {
    const climb =
        'Anyone can climb: run a node, bond it, then earn a seat as an '
        'attester and a producer.';
    const atLaunch =
        'At launch the project runs every block producer and attester. '
        'Anyone can run a node and check every block.';

    testWidgets('testnet: anyone can climb', (tester) async {
      AppNetwork.debugOverride(signingNetworks, saved: 'testnet');
      await pump(tester, const NetworkNodesScreen());
      expect(find.textContaining(climb), findsOneWidget);
      expect(find.textContaining(atLaunch), findsNothing);
      expect(
        find.text('Locks a bond and is paid each settlement epoch.'),
        findsOneWidget,
      );
    });

    testWidgets('mainnet: the project runs producers and attesters', (
      tester,
    ) async {
      AppNetwork.debugOverride(signingNetworks, saved: 'mainnet');
      await pump(tester, const NetworkNodesScreen());
      expect(find.textContaining(atLaunch), findsOneWidget);
      for (final promise in [
        'Anyone can climb',
        'earn a seat',
        'is paid each settlement epoch',
        'before they are paid',
        'before a reading is paid',
      ]) {
        expect(find.textContaining(promise), findsNothing, reason: promise);
      }
      expect(find.text('Locks a bond.'), findsOneWidget);
      // Still offered: running a node is open to everyone.
      expect(find.text('Run a node'), findsOneWidget);
    });

    for (final (network, promisesPay) in const [
      ('testnet', true),
      ('mainnet', false),
    ]) {
      testWidgets('$network: the tour promises WRF: $promisesPay', (
        tester,
      ) async {
        AppNetwork.debugOverride(signingNetworks, saved: network);
        await pump(tester, const OnboardingTourScreen());
        final promise = find.textContaining(
          RegExp(r'\b(earns?|rewards?)\b', caseSensitive: false),
        );
        var promises = promise.evaluate().length;
        for (var page = 0; page < 2; page++) {
          await tester.tap(find.text('Next'));
          await tester.pumpAndSettle();
          promises += promise.evaluate().length;
        }
        expect(promises, promisesPay ? greaterThan(0) : 0);
      });
    }

    for (final (network, text) in const [
      ('testnet', 'Link a weather station to start earning credits'),
      ('mainnet', 'Link a weather station to share its readings'),
    ]) {
      testWidgets('$network, no linked station: "$text"', (tester) async {
        AppNetwork.debugOverride(signingNetworks, saved: network);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appPreferencesStoreProvider.overrideWithValue(
                TestAppPreferencesStore(),
              ),
              featureFlagsProvider.overrideWith(_Flags.new),
              walletProvider.overrideWith(_NoWallet.new),
              apiClientProvider.overrideWithValue(
                ApiClient(
                  dio: stubDio(
                    StubHttpAdapter((_) => (200, {'stations': <Object>[]})),
                  ),
                ),
              ),
            ],
            child: const MaterialApp(home: PwsDashboardScreen()),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text(text), findsOneWidget);
      });
    }

    test('node payments are stated on testnet only', () {
      AppNetwork.debugOverride(signingNetworks, saved: 'testnet');
      expect(kNodePaymentsNotice, startsWith('Bonded nodes are paid.'));
      AppNetwork.activate('mainnet');
      expect(
        kNodePaymentsNotice,
        'This list does not show node payments yet.',
      );
    });

    test('registering this phone promises no pay on mainnet', () {
      AppNetwork.debugOverride(signingNetworks, saved: 'testnet');
      const status = MobileStationStatus(MobileStationPhase.none);
      expect(status.message, MobileStationStatus.notRegisteredMessage);
      AppNetwork.activate('mainnet');
      expect(status.message, isNot(contains('earn')));
      expect(status.message, contains('tap Collect Now'));
    });
  });

  test('station request answers name no network', () {
    for (final refusal in RegistrarRefusal.values) {
      expect(refusal.userMessage.toLowerCase(), isNot(contains('testnet')));
    }
  });
}

class _Flags extends FeatureFlagsNotifier {
  @override
  FeatureFlags build() => const FeatureFlags();
}

class _NoWallet extends WalletNotifier {
  @override
  Future<WalletModel?> build() async => null;
}

class _NotFound implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => ResponseBody.fromString(jsonEncode({}), 404);

  @override
  void close({bool force = false}) {}
}
