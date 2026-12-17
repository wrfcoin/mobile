import 'package:bip39/bip39.dart' as bip39;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wrfcoin_mobile/core/feature_flags/feature_flags.dart';
import 'package:wrfcoin_mobile/core/network/app_network.dart';
import 'package:wrfcoin_mobile/features/wallet/data/models/wallet_model.dart';
import 'package:wrfcoin_mobile/features/wallet/presentation/providers/passkey_wallet_provider.dart';
import 'package:wrfcoin_mobile/features/wallet/presentation/providers/transactions_provider.dart';
import 'package:wrfcoin_mobile/features/wallet/presentation/providers/wallet_provider.dart';
import 'package:wrfcoin_mobile/features/wallet/presentation/screens/wallet_screen.dart';
import 'package:wrfcoin_mobile/features/wallet/presentation/screens/create_wallet_screen.dart';
import 'package:wrfcoin_mobile/features/wallet/presentation/screens/import_wallet_screen.dart';
import 'package:wrfcoin_mobile/features/wallet/presentation/screens/recovery_phrase_screen.dart';
import 'package:wrfcoin_mobile/services/auth/biometric_service.dart';
import 'package:wrfcoin_mobile/services/auth/login_attempt_guard.dart';
import 'package:wrfcoin_mobile/services/crypto/key_manager.dart';
import 'package:wrfcoin_mobile/services/crypto/wallet_secure_storage.dart';
import 'package:wrfcoin_mobile/services/crypto/wallet_setup_service.dart';
import 'package:wrfcoin_mobile/services/referral/referral_service.dart';
import 'package:wrfcoin_mobile/services/api/api_client.dart';
import 'package:wrfcoin_mobile/services/security/screen_security_service.dart';
import 'package:dio/dio.dart';

import '../../../../test_helpers/fakes.dart';
import '../../../../test_helpers/screenshot_fonts.dart';
import '../../../../test_helpers/signing_networks.dart';

// Public BIP-39 all-zero test phrases, never a wallet. Compared as booleans so
// a failure never prints them.
final _phrases = {
  12: '${'abandon ' * 11}about',
  24: '${'abandon ' * 23}art',
};
const _addresses = {
  12: '0x3f995ceb27e8177077dbed8b1e4f696af74da492',
  24: '0x8c5c2fb4c5f11ff2b9f33e5918ca1e12b8b3711d',
};

class _NoReferral extends ReferralService {
  _NoReferral() : super(apiClient: ApiClient(dio: Dio()));
  @override
  Future<bool> trackReferralAttributionOnSignup({
    required String refereeAddress,
  }) async => true;
}

class _NoWallet extends WalletNotifier {
  @override
  Future<WalletModel?> build() async => null;
}

class _NoTransactions extends TransactionsNotifier {
  @override
  Future<TransactionsState> build() async => TransactionsState.empty;
}

class _Api extends ApiClient {
  _Api() : super(dio: Dio());
  @override
  Future<bool> signInNow() async => true;
}

/// Counts what was asked for; the words themselves are real random ones.
class _RecordingSetup extends WalletSetupService {
  final asked = <int>[];
  final made = <String>[];
  @override
  Future<WalletCredentials> generateWallet({
    int words = WalletSetupService.defaultWordCount,
  }) async {
    asked.add(words);
    final wallet = await super.generateWallet(words: words);
    made.add(wallet.mnemonic);
    return wallet;
  }
}

void main() {
  late InMemoryKeyValueStorage storage;
  late FakeScreenSecurityClient security;
  late _RecordingSetup setup;

  setUpAll(loadFlutterCacheFonts);
  setUp(() {
    LoginAttemptGuard.resetIsolateStateForTest();
    storage = InMemoryKeyValueStorage();
    security = FakeScreenSecurityClient();
    setup = _RecordingSetup();
  });
  tearDown(AppNetwork.debugReset);

  Future<void> pump(
    WidgetTester tester,
    Widget screen, {
    Size size = const Size(390, 3000),
    double textScale = 1,
    List<Override> extra = const [],
  }) async {
    LoginAttemptGuard.resetIsolateStateForTest();
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final biometric = BiometricService(
      client: FakeLocalAuthClient(authenticateResult: true),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          keyManagerProvider.overrideWithValue(
            KeyManager(biometric: biometric, storage: storage),
          ),
          biometricServiceProvider.overrideWithValue(biometric),
          walletSetupServiceProvider.overrideWithValue(setup),
          walletSecureStorageProvider.overrideWithValue(
            FakeWalletSecureStorage(),
          ),
          referralServiceProvider.overrideWithValue(_NoReferral()),
          screenSecurityClientProvider.overrideWithValue(security),
          apiClientProvider.overrideWithValue(_Api()),
          ...extra,
        ],
        child: MaterialApp.router(
          routerConfig: GoRouter(
            routes: [
              GoRoute(path: '/', builder: (_, _) => screen),
              GoRoute(
                path: '/wallet',
                builder: (_, _) => const Scaffold(body: Text('Wallet home')),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Finder wordTile(int number) => find.byWidgetPredicate(
    (w) => w is Text && RegExp('^$number\\. [a-z]+\$').hasMatch(w.data ?? ''),
  );

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Finder wordFields() => find.byWidgetPredicate(
    (w) =>
        w is TextField && (w.decoration?.labelText ?? '').startsWith('Word #'),
  );

  Future<void> answerWordCheck(WidgetTester tester, String phrase) async {
    final words = phrase.split(' ');
    expect(wordFields(), findsNWidgets(3));
    for (final field in tester.widgetList<TextField>(wordFields()).toList()) {
      final label = field.decoration!.labelText!;
      await tester.enterText(
        find.byWidgetPredicate(
          (w) => w is TextField && w.controller == field.controller,
        ),
        words[int.parse(label.substring('Word #'.length)) - 1],
      );
      expect(field.autocorrect, isFalse);
      expect(field.enableSuggestions, isFalse);
    }
    await tester.pump();
  }

  Future<void> waitForHome(WidgetTester tester) async {
    for (
      var i = 0;
      i < 60 && find.text('Wallet home').evaluate().isEmpty;
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(find.text('Wallet home'), findsOneWidget);
  }

  group('create', () {
    for (final network in ['testnet', 'mainnet']) {
      testWidgets('$network: 24 words unless the user asks for 12', (
        tester,
      ) async {
        AppNetwork.debugOverride(signingNetworks, saved: network);
        await pump(tester, const CreateWalletScreen());
        expect(find.text('Use 12 words instead'), findsOneWidget);
        await tester.tap(find.text('Generate Wallet'));
        await settle(tester);
        expect(setup.asked, [24]);
        expect(find.text('Recovery phrase (24 words)'), findsOneWidget);
        for (var n = 1; n <= 24; n++) {
          expect(wordTile(n), findsOneWidget, reason: 'word $n');
        }
        expect(security.protectionEnabled, isTrue);

        await answerWordCheck(tester, setup.made.single);
        await tester.tap(find.text('Complete Setup'));
        await waitForHome(tester);
        expect(
          await storage.read(key: 'wrf_mnemonic') == setup.made.single,
          isTrue,
        );
        expect(security.protectionEnabled, isFalse);
      });
    }

    testWidgets('12 words can be chosen before generating', (tester) async {
      await pump(tester, const CreateWalletScreen());
      await tester.tap(find.text('Use 12 words instead'));
      await tester.pump();
      expect(setup.asked, isEmpty);
      await tester.tap(find.text('Generate Wallet'));
      await settle(tester);
      expect(setup.asked, [12]);
      expect(find.text('Recovery phrase (12 words)'), findsOneWidget);
      expect(wordTile(12), findsOneWidget);
      expect(wordTile(13), findsNothing);
    });

    testWidgets('changing the length replaces the words and the check', (
      tester,
    ) async {
      await pump(tester, const CreateWalletScreen());
      await tester.tap(find.text('Generate Wallet'));
      await settle(tester);
      await tester.tap(find.text('Use 12 words instead'));
      await settle(tester);
      expect(setup.asked, [24, 12]);
      expect(find.text('Recovery phrase (12 words)'), findsOneWidget);
      expect(wordTile(13), findsNothing);
      expect(security.protectionEnabled, isTrue);
      await answerWordCheck(tester, setup.made.last);
      await tester.tap(find.text('Complete Setup'));
      await waitForHome(tester);
      expect(
        await storage.read(key: 'wrf_mnemonic') == setup.made.last,
        isTrue,
      );
    });
  });

  for (final (network, saved, subtitle) in const [
    ('testnet', false, 'in a browser tab'),
    ('mainnet', false, 'View one you already have'),
    ('mainnet', true, 'View only · 0x8c5c…711d'),
  ]) {
    testWidgets('$network, no wallet yet, passkey address saved: $saved', (
      tester,
    ) async {
      AppNetwork.debugOverride(signingNetworks, saved: network);
      SharedPreferences.setMockInitialValues({
        if (saved) PasskeyAddressNotifier.storageKey: _addresses[24]!,
      });
      final prefs = await SharedPreferences.getInstance();
      await pump(
        tester,
        const WalletScreen(),
        extra: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          walletProvider.overrideWith(_NoWallet.new),
          transactionsProvider.overrideWith(_NoTransactions.new),
        ],
      );
      await settle(tester);
      expect(find.text('Create Wallet'), findsOneWidget);
      expect(find.textContaining(subtitle), findsOneWidget);
    });
  }

  group('import', () {
    for (final network in ['testnet', 'mainnet']) {
      for (final words in [12, 24]) {
        testWidgets('$network: $words words restore the same address', (
          tester,
        ) async {
          AppNetwork.debugOverride(signingNetworks, saved: network);
          await pump(tester, const ImportWalletScreen());
          await tester.enterText(
            find.byType(TextFormField),
            '  ${_phrases[words]!.toUpperCase()}\n',
          );
          await tester.tap(find.text('Verify Recovery'));
          await settle(tester);
          await answerWordCheck(tester, _phrases[words]!);
          await tester.tap(find.text('Complete Recovery'));
          await waitForHome(tester);
          expect(await storage.read(key: 'wrf_address'), _addresses[words]);
        });
      }
    }

    testWidgets('a missing word is counted, and nothing is stored', (
      tester,
    ) async {
      await pump(tester, const ImportWalletScreen());
      await tester.enterText(find.byType(TextFormField), 'abandon ' * 23);
      await tester.tap(find.text('Verify Recovery'));
      await settle(tester);
      expect(
        find.text('A recovery phrase has 12 or 24 words. You entered 23.'),
        findsOneWidget,
      );
      expect(wordFields(), findsNothing);
      expect(await storage.read(key: 'wrf_address'), isNull);
    });

    testWidgets('the phone keyboard is told not to learn the words', (
      tester,
    ) async {
      await pump(tester, const ImportWalletScreen());
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.autocorrect, isFalse);
      expect(field.enableSuggestions, isFalse);
    });
  });

  group('the words fit a 390 px phone', () {
    // The longest BIP-39 words have 8 letters.
    final long = bip39.entropyToMnemonic('ab' * 32);
    Future<void> reveal(WidgetTester tester, double scale) async {
      await storage.write(key: 'wrf_address', value: _addresses[24]);
      await storage.write(key: 'wrf_mnemonic', value: long);
      await pump(
        tester,
        const RecoveryPhraseScreen(),
        size: const Size(390, 844),
        textScale: scale,
      );
      final field = find.byKey(const Key('recovery-confirm-field'));
      await tester.scrollUntilVisible(
        field,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.enterText(field, revealPhraseConfirmation);
      await tester.pump();
      final button = find.byKey(const Key('recovery-reveal'));
      await tester.scrollUntilVisible(
        button,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(button);
      await settle(tester);
    }

    for (final scale in [1.0, 1.3, 2.0, 3.0]) {
      testWidgets('text size x$scale: every word whole, on one line, '
          'reachable', (tester) async {
        await reveal(tester, scale);
        final list = find.byType(Scrollable).first;
        for (var n = 1; n <= 24; n++) {
          await tester.scrollUntilVisible(wordTile(n), 80, scrollable: list);
          final rect = tester.getRect(wordTile(n));
          expect(rect.left, greaterThanOrEqualTo(0), reason: 'word $n');
          expect(rect.right, lessThanOrEqualTo(390), reason: 'word $n');
          final paragraph = tester.renderObject<RenderParagraph>(
            find.descendant(of: wordTile(n), matching: find.byType(RichText)),
          );
          expect(paragraph.didExceedMaxLines, isFalse, reason: 'word $n');
          expect(
            paragraph.getMaxIntrinsicWidth(double.infinity),
            lessThanOrEqualTo(paragraph.size.width + 0.5),
            reason: 'word $n is split or cut',
          );
        }
        await tester.scrollUntilVisible(
          find.byKey(const Key('recovery-done')),
          80,
          scrollable: list,
        );
        expect(tester.takeException(), isNull);
      });
    }
  });
}
