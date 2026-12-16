import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wrfcoin_mobile/core/network/app_network.dart';
import 'package:wrfcoin_mobile/core/network/network_preferences.dart';
import 'package:wrfcoin_mobile/core/routing/app_router.dart';
import 'package:wrfcoin_mobile/features/settings/presentation/widgets/network_widgets.dart';
import 'package:wrfcoin_mobile/services/storage/local_db.dart';

import '../../test_helpers/app_harness.dart';
import '../../test_helpers/signing_networks.dart';

final _mainnetDefault = NetworkCatalog(
  testnet: signingNetworks.testnet,
  mainnet: signingNetworks.mainnet,
  defaultNetwork: WrfNetwork.mainnet,
);
final _testnetOnly = NetworkCatalog(
  testnet: signingNetworks.testnet,
  mainnet: null,
  defaultNetwork: WrfNetwork.testnet,
);

/// What an earlier version leaves behind after its first start.
const _olderVersion = <String, Object>{
  'onboarding.completed': true,
  'welcome.seen': true,
};

/// The build default is for new installs. Someone who already used the app was
/// on testnet, and stays there until they choose.
void main() {
  tearDown(AppNetwork.debugReset);

  /// One app start. [wallet] is whether a wallet is saved on the phone.
  Future<(WrfNetwork, bool notice)> start(
    NetworkCatalog build, {
    bool wallet = false,
  }) async {
    AppNetwork.debugOverride(build);
    final prefs = await SharedPreferences.getInstance();
    final profile = await NetworkPreferences.load(
      prefs: prefs,
      hasWallet: () async => wallet,
    );
    return (profile.network, NetworkPreferences.mainnetNoticePending(prefs));
  }

  group('where an install starts', () {
    test('a new install uses the build default, on every start', () async {
      SharedPreferences.setMockInitialValues({});
      expect(await start(_mainnetDefault), (WrfNetwork.mainnet, false));
      // By the next start the app has data and a wallet of its own.
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('welcome.seen', true);
      expect(
        await start(_mainnetDefault, wallet: true),
        (WrfNetwork.mainnet, false),
      );
    });

    test('an upgraded install stays on testnet and is told once', () async {
      SharedPreferences.setMockInitialValues(_olderVersion);
      expect(await start(_mainnetDefault), (WrfNetwork.testnet, true));
      expect(await start(_mainnetDefault), (WrfNetwork.testnet, true));
      final prefs = await SharedPreferences.getInstance();
      await NetworkPreferences.markMainnetNoticeSeen(prefs);
      expect(await start(_mainnetDefault), (WrfNetwork.testnet, false));
    });

    test('a saved wallet alone marks an upgraded install', () async {
      SharedPreferences.setMockInitialValues({});
      expect(
        await start(_mainnetDefault, wallet: true),
        (WrfNetwork.testnet, true),
      );
    });

    test('unreadable wallet storage counts as an upgraded install', () async {
      SharedPreferences.setMockInitialValues({});
      AppNetwork.debugOverride(_mainnetDefault);
      final profile = await NetworkPreferences.load(
        hasWallet: () async => throw StateError('unreadable'),
      );
      expect(profile.network, WrfNetwork.testnet);
    });

    for (final (saved, network) in [
      ('testnet', WrfNetwork.testnet),
      ('mainnet', WrfNetwork.mainnet),
    ]) {
      test('a saved choice ($saved) is followed, with no notice', () async {
        SharedPreferences.setMockInitialValues({
          ..._olderVersion,
          NetworkPreferences.prefsKey: saved,
        });
        expect(await start(_mainnetDefault), (network, false));
      });
    }

    test('switching to mainnet ends the notice for good', () async {
      SharedPreferences.setMockInitialValues(_olderVersion);
      await start(_mainnetDefault);
      await NetworkPreferences.saveChoice(WrfNetwork.mainnet);
      expect(await start(_mainnetDefault), (WrfNetwork.mainnet, false));
      await NetworkPreferences.saveChoice(WrfNetwork.testnet);
      expect(await start(_mainnetDefault), (WrfNetwork.testnet, false));
    });

    test('the notice waits for a build that has mainnet', () async {
      SharedPreferences.setMockInitialValues(_olderVersion);
      expect(await start(_testnetOnly), (WrfNetwork.testnet, false));
      expect(await start(_mainnetDefault), (WrfNetwork.testnet, true));
    });

    test('an upgrade to a build that defaults to testnet tells too', () async {
      SharedPreferences.setMockInitialValues(_olderVersion);
      expect(await start(signingNetworks), (WrfNetwork.testnet, true));
    });

    test('a new install on a testnet default is told only if the default '
        'later changes', () async {
      SharedPreferences.setMockInitialValues({});
      expect(await start(signingNetworks), (WrfNetwork.testnet, false));
      expect(
        await start(signingNetworks, wallet: true),
        (WrfNetwork.testnet, false),
      );
      expect(
        await start(_mainnetDefault, wallet: true),
        (WrfNetwork.testnet, true),
      );
    });
  });

  group('the notice', () {
    late AppDatabase db;
    setUp(() => db = createTestDatabase());
    tearDown(() => db.close());
    final notice = find.byKey(const Key('mainnet-available-notice'));

    Future<void> open(WidgetTester tester) async {
      await start(_mainnetDefault);
      await tester.pumpWidget(await buildTestApp(db: db));
      await pumpFrames(tester, frames: 8);
    }

    testWidgets('says what mainnet is, once', (tester) async {
      SharedPreferences.setMockInitialValues(_olderVersion);
      await open(tester);
      expect(notice, findsOneWidget);
      for (final text in [
        'still on Testnet',
        'starts at zero',
        'register your station again',
      ]) {
        expect(find.textContaining(text), findsOneWidget, reason: text);
      }
      expect(
        find.textContaining(RegExp('reward|earn', caseSensitive: false)),
        findsNothing,
      );
      await tester.tap(find.text('Stay on Testnet'));
      await pumpFrames(tester);
      expect(notice, findsNothing);

      await tester.pumpWidget(const SizedBox());
      await open(tester);
      expect(notice, findsNothing);
    });

    testWidgets('can open the network setting', (tester) async {
      SharedPreferences.setMockInitialValues(_olderVersion);
      await open(tester);
      await tester.tap(find.text('See networks'));
      await pumpUntilFound(tester, find.byType(NetworkSettingsCard));
      await pumpFrames(tester);
      expect(notice, findsNothing);
      final router = ProviderScope.containerOf(
        tester.element(find.byType(NetworkSettingsCard)),
      ).read(appRouterProvider);
      expect(
        router.routerDelegate.currentConfiguration.uri.path,
        '/profile/settings',
      );
      // Looking is not switching.
      expect(AppNetwork.active.network, WrfNetwork.testnet);
    });

    testWidgets('a new install does not see it', (tester) async {
      SharedPreferences.setMockInitialValues({});
      await open(tester);
      expect(notice, findsNothing);
    });
  });
}
