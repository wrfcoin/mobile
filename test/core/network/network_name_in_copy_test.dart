import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wrfcoin_mobile/core/errors/dio_error_mapper.dart';
import 'package:wrfcoin_mobile/core/network/app_network.dart';
import 'package:wrfcoin_mobile/features/collector/data/services/station_registrar_service.dart';
import 'package:wrfcoin_mobile/features/competitions/data/repositories/competition_repository.dart';
import 'package:wrfcoin_mobile/features/competitions/presentation/screens/competitions_screen.dart';
import 'package:wrfcoin_mobile/features/forecast_check/data/repositories/forecast_check_repository.dart';
import 'package:wrfcoin_mobile/features/forecast_check/presentation/screens/forecast_check_screen.dart';
import 'package:wrfcoin_mobile/features/governance/data/repositories/governance_repository_impl.dart';
import 'package:wrfcoin_mobile/features/governance/presentation/screens/proposal_list_screen.dart';
import 'package:wrfcoin_mobile/features/governance/presentation/widgets/voting_closed_notice.dart';
import 'package:wrfcoin_mobile/features/network_nodes/data/repositories/network_nodes_repository.dart';
import 'package:wrfcoin_mobile/features/network_nodes/presentation/screens/network_nodes_screen.dart';
import 'package:wrfcoin_mobile/features/social/proof_card_link.dart';
import 'package:wrfcoin_mobile/features/wallet/presentation/widgets/transaction_history_unavailable_card.dart';
import 'package:wrfcoin_mobile/features/weather/presentation/screens/forecast_dashboard.dart';

import '../../features/competitions/competition_fixtures.dart';
import '../../features/forecast_check/forecast_check_fixtures.dart';
import '../../features/governance/fixtures/advisory_api.dart';
import '../../features/network_nodes/network_nodes_fixtures.dart';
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

  test('station request answers name no network', () {
    for (final refusal in RegistrarRefusal.values) {
      expect(refusal.userMessage.toLowerCase(), isNot(contains('testnet')));
    }
  });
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
