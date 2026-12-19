import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:wrfcoin_mobile/core/errors/failures.dart';
import 'package:wrfcoin_mobile/core/network/app_network.dart';
import 'package:wrfcoin_mobile/core/network/web_origin.dart';
import 'package:wrfcoin_mobile/features/wallet/data/models/wallet_model.dart';
import 'package:wrfcoin_mobile/features/wallet/data/repositories/wallet_repository_impl.dart';
import 'package:wrfcoin_mobile/features/wallet/presentation/providers/passkey_wallet_provider.dart';
import 'package:wrfcoin_mobile/features/wallet/presentation/providers/wallet_provider.dart';
import 'package:wrfcoin_mobile/features/wallet/presentation/screens/passkey_wallet_screen.dart';

import '../../../../test_helpers/fakes.dart';
import '../../../../test_helpers/signing_networks.dart';

const _address = '0x59b3000000000000000000000000000000f057a1';

class _NoPhoneWallet extends WalletNotifier {
  @override
  Future<WalletModel?> build() async => null;
}

class _Balance extends FakeWalletRepository {
  _Balance(this.answer);
  final Either<Failure, WalletModel> Function(String) answer;
  final asked = <String>[];

  @override
  Future<Either<Failure, WalletModel>> getWallet(String address) async {
    asked.add(address);
    return answer(address);
  }
}

class _RecordingBrowser extends PasskeyBrowser {
  _RecordingBrowser({this.result = true});
  final bool result;
  int opened = 0;

  @override
  Future<bool> open() async {
    opened++;
    return result;
  }
}

void main() {
  late String? clipboard;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    clipboard = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.getData') {
            return clipboard == null ? null : {'text': clipboard};
          }
          return null;
        });
  });

  Future<void> pump(
    WidgetTester tester, {
    PasskeyBrowser? browser,
    _Balance? repository,
  }) async {
    tester.view.physicalSize = const Size(390, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final router = GoRouter(
      routes: [
        GoRoute(path: '/', builder: (_, _) => const PasskeyWalletScreen()),
        GoRoute(
          path: '/wallet/create',
          builder: (_, _) => const Text('create screen'),
        ),
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          walletProvider.overrideWith(_NoPhoneWallet.new),
          passkeyBrowserProvider.overrideWithValue(
            browser ?? _RecordingBrowser(),
          ),
          walletRepositoryProvider.overrideWithValue(
            repository ??
                _Balance(
                  (a) => Right(WalletModel(address: a, balance: '150000000')),
                ),
          ),
        ],
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('getting coins', () {
    tearDown(AppNetwork.debugReset);

    for (final (network, offersCoins) in const [
      ('testnet', true),
      ('mainnet', false),
    ]) {
      testWidgets('$network: the page offers test tokens: $offersCoins', (
        tester,
      ) async {
        AppNetwork.debugOverride(signingNetworks, saved: network);
        SharedPreferences.setMockInitialValues({
          PasskeyAddressNotifier.storageKey: _address,
        });
        await pump(tester);
        final matcher = offersCoins ? findsOneWidget : findsNothing;
        expect(find.textContaining('get test tokens'), matcher);
        expect(find.text('Send or get tokens'), matcher);
        expect(find.byKey(const Key('passkey-open-page')), findsOneWidget);
      });
    }
  });

  group('opening the page', () {
    testWidgets('the button opens the browser tab', (tester) async {
      final browser = _RecordingBrowser();
      await pump(tester, browser: browser);
      await tester.tap(find.byKey(const Key('passkey-open-page')));
      await tester.pumpAndSettle();
      expect(browser.opened, 1);
      expect(find.byKey(const Key('passkey-open-failed')), findsNothing);
    });

    testWidgets('no browser: says where to go instead', (tester) async {
      await pump(tester, browser: _RecordingBrowser(result: false));
      await tester.tap(find.byKey(const Key('passkey-open-page')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('passkey-open-failed')), findsOneWidget);
    });

    test('tries the in-app tab first, then the browser', () async {
      final modes = <LaunchMode>[];
      final urls = <Uri>[];
      final browser = PasskeyBrowser(
        launch: (url, {mode = LaunchMode.platformDefault}) async {
          modes.add(mode);
          urls.add(url);
          if (mode == LaunchMode.inAppBrowserView) throw StateError('no tab');
          return true;
        },
      );
      expect(await browser.open(), isTrue);
      expect(modes, [
        LaunchMode.inAppBrowserView,
        LaunchMode.externalApplication,
      ]);
      expect(
        urls.toSet().single.toString(),
        'https://testnet.wrfcoin.com/wallet/passkey',
      );
    });

    test(
      'both attempts follow the active profile, never the API host',
      () async {
        addTearDown(AppNetwork.debugReset);
        AppNetwork.debugOverride(signingNetworks, saved: 'mainnet');
        final urls = <String>[];
        final browser = PasskeyBrowser(
          launch: (url, {mode = LaunchMode.platformDefault}) async {
            urls.add(url.toString());
            return mode == LaunchMode.externalApplication;
          },
        );
        expect(await browser.open(), isTrue);
        AppNetwork.activate('testnet');
        expect(await browser.open(), isTrue);
        expect(urls, [
          'https://mainnet.wrfcoin.com/wallet/passkey',
          'https://mainnet.wrfcoin.com/wallet/passkey',
          'https://testnet.wrfcoin.com/wallet/passkey',
          'https://testnet.wrfcoin.com/wallet/passkey',
        ]);
      },
    );

    testWidgets('mainnet browser fallback names only the mainnet site', (
      tester,
    ) async {
      addTearDown(AppNetwork.debugReset);
      AppNetwork.debugOverride(signingNetworks, saved: 'mainnet');
      await pump(tester, browser: _RecordingBrowser(result: false));
      await tester.tap(find.byKey(const Key('passkey-open-page')));
      await tester.pumpAndSettle();
      final fallback = tester.widget<SelectableText>(
        find.byKey(const Key('passkey-open-failed')),
      );
      expect(
        fallback.data,
        contains('https://mainnet.wrfcoin.com/wallet/passkey'),
      );
      expect(find.textContaining('Create your passkey'), findsNothing);
    });

    for (final id in ['777', '112']) {
      testWidgets('no passkey website for an unmatched chain $id', (
        tester,
      ) async {
        addTearDown(AppNetwork.debugReset);
        final selected = id == '777' ? WrfNetwork.testnet : WrfNetwork.mainnet;
        final profile = NetworkProfile(
          network: selected,
          chainId: id,
          apiBaseUrl: 'https://example.org/api',
        );
        AppNetwork.debugOverride(
          NetworkCatalog(
            testnet: selected == WrfNetwork.testnet
                ? profile
                : const NetworkProfile(
                    network: WrfNetwork.testnet,
                    chainId: '777',
                    apiBaseUrl: 'https://example.org/api',
                  ),
            mainnet: selected == WrfNetwork.mainnet ? profile : null,
            defaultNetwork: selected,
          ),
        );
        expect(webOriginFor(profile), isNull);
        if (selected == WrfNetwork.mainnet) {
          // Mainnet 112 is excluded by selection. Also check that the
          // unmatched Testnet fallback cannot open any wallet website.
          expect(AppNetwork.catalog.selectable, isNot(contains(profile)));
          expect(AppNetwork.active.isMainnet, isFalse);
        }
        expect(AppNetwork.active.chainId, '777');
        var calls = 0;
        final browser = PasskeyBrowser(
          launch: (url, {mode = LaunchMode.platformDefault}) async {
            calls++;
            return true;
          },
        );
        expect(await browser.open(), isFalse);
        expect(calls, 0);
        await pump(tester, browser: browser);
        final button = tester.widget<ElevatedButton>(
          find.byKey(const Key('passkey-open-page')),
        );
        expect(button.onPressed, isNull);
        expect(
          find.textContaining('unavailable for this network'),
          findsOneWidget,
        );
      });
    }

    test('nothing can open it: false, not a throw', () async {
      final browser = PasskeyBrowser(
        launch: (url, {mode = LaunchMode.platformDefault}) async => false,
      );
      expect(await browser.open(), isFalse);
    });
  });

  group('bringing the address back', () {
    testWidgets('Paste fills in an address, Save shows it as view only', (
      tester,
    ) async {
      final repository = _Balance(
        (a) => Right(WalletModel(address: a, balance: '150000000')),
      );
      await pump(tester, repository: repository);
      clipboard = ' ${_address.toUpperCase().replaceFirst('0X', '0x')} ';
      await tester.tap(find.byKey(const Key('passkey-paste')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('passkey-save')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('passkey-view-only')), findsOneWidget);
      expect(find.text(_address), findsOneWidget, reason: 'stored lowercase');
      expect(repository.asked, [_address]);
      expect(find.text('1.5 WRF'), findsOneWidget);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(PasskeyAddressNotifier.storageKey), _address);
    });

    testWidgets('a clipboard without an address never reaches the screen', (
      tester,
    ) async {
      await pump(tester);
      clipboard = 'abandon ability able about above absent absorb abstract';
      await tester.tap(find.byKey(const Key('passkey-paste')));
      await tester.pumpAndSettle();

      expect(find.textContaining('abandon'), findsNothing);
      expect(
        find.text("The clipboard doesn't hold a wallet address."),
        findsOneWidget,
      );
    });

    testWidgets('a typed non-address is refused and nothing is saved', (
      tester,
    ) async {
      await pump(tester);
      await tester.enterText(
        find.byKey(const Key('passkey-address-field')),
        'not-an-address',
      );
      await tester.tap(find.byKey(const Key('passkey-save')));
      await tester.pumpAndSettle();

      expect(find.text('That is not a 0x… wallet address.'), findsOneWidget);
      expect(find.byKey(const Key('passkey-view-only')), findsNothing);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(PasskeyAddressNotifier.storageKey), isNull);
    });

    testWidgets('a failed balance read never shows a number', (tester) async {
      SharedPreferences.setMockInitialValues({
        PasskeyAddressNotifier.storageKey: _address,
      });
      await pump(
        tester,
        repository: _Balance((_) => const Left(ServerFailure('down'))),
      );
      await tester.pump(const Duration(seconds: 1));
      final balance = tester.widget<Text>(
        find.byKey(const Key('passkey-balance')),
      );
      expect(balance.data, isNot(contains('WRF')));
    });

    testWidgets('Remove forgets the address', (tester) async {
      SharedPreferences.setMockInitialValues({
        PasskeyAddressNotifier.storageKey: _address,
      });
      await pump(tester);
      await tester.ensureVisible(find.byKey(const Key('passkey-remove')));
      await tester.tap(find.byKey(const Key('passkey-remove')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('passkey-view-only')), findsNothing);
      expect(find.byKey(const Key('passkey-address-field')), findsOneWidget);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(PasskeyAddressNotifier.storageKey), isNull);
    });

    test('a corrupt saved value reads as nothing saved', () async {
      SharedPreferences.setMockInitialValues({
        PasskeyAddressNotifier.storageKey: 'garbage',
      });
      final container = ProviderContainer();
      addTearDown(container.dispose);
      expect(await container.read(passkeyAddressProvider.future), isNull);
    });
  });

  group('on mainnet', () {
    setUp(() => AppNetwork.debugOverride(signingNetworks, saved: 'mainnet'));
    tearDown(AppNetwork.debugReset);

    testWidgets('it is no way to start, but an existing one can be added', (
      tester,
    ) async {
      await pump(tester);
      expect(
        find.textContaining('start with a wallet that has recovery words'),
        findsOneWidget,
      );
      expect(find.textContaining('Create your passkey'), findsNothing);
      expect(find.textContaining('no phrase to write down'), findsNothing);
      expect(find.textContaining('earn'), findsNothing);

      await tester.enterText(
        find.byKey(const Key('passkey-address-field')),
        _address,
      );
      await tester.tap(find.byKey(const Key('passkey-save')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('passkey-view-only')), findsOneWidget);
      expect(find.text('1.5 WRF'), findsOneWidget);
    });

    testWidgets('a saved one is still shown', (tester) async {
      SharedPreferences.setMockInitialValues({
        PasskeyAddressNotifier.storageKey: _address,
      });
      await pump(tester);
      expect(find.byKey(const Key('passkey-view-only')), findsOneWidget);
      expect(find.text('1.5 WRF'), findsOneWidget);
      expect(find.byKey(const Key('passkey-open-page')), findsOneWidget);
    });
  });

  group('what it says', () {
    testWidgets('states the limits, and never claims a sign-in', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({
        PasskeyAddressNotifier.storageKey: _address,
      });
      await pump(tester);

      expect(find.byKey(const Key('passkey-limits')), findsOneWidget);
      expect(find.textContaining("so it can't send or sign"), findsOneWidget);
      expect(
        find.textContaining('needs a wallet with recovery words'),
        findsOneWidget,
      );
      expect(find.textContaining('Signed in'), findsNothing);
      expect(find.textContaining('signed in'), findsNothing);
      expect(find.text('Send'), findsNothing);
    });

    testWidgets('offers a wallet with recovery words for collecting', (
      tester,
    ) async {
      await pump(tester);
      await tester.ensureVisible(
        find.byKey(const Key('passkey-add-phone-wallet')),
      );
      await tester.tap(find.byKey(const Key('passkey-add-phone-wallet')));
      await tester.pumpAndSettle();
      expect(find.text('create screen'), findsOneWidget);
    });
  });
}
