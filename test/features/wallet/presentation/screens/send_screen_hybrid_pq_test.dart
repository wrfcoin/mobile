import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';
import 'package:go_router/go_router.dart';
import 'package:wrfcoin_mobile/features/wallet/data/models/tagged_key_status.dart';
import 'package:wrfcoin_mobile/features/wallet/data/models/wallet_model.dart';
import 'package:wrfcoin_mobile/features/wallet/data/repositories/wallet_repository_impl.dart';
import 'package:wrfcoin_mobile/features/wallet/presentation/providers/transactions_provider.dart';
import 'package:wrfcoin_mobile/features/wallet/presentation/providers/wallet_provider.dart';
import 'package:wrfcoin_mobile/features/wallet/presentation/screens/send_screen.dart';
import 'package:wrfcoin_mobile/services/auth/biometric_service.dart';
import 'package:wrfcoin_mobile/services/crypto/key_manager.dart';
import 'package:wrfcoin_mobile/services/crypto/pq_hybrid.dart';
import 'package:wrfcoin_mobile/services/crypto/wallet_secure_storage.dart';
import 'package:wrfcoin_mobile/services/crypto/wallet_setup_service.dart';

import '../../../../test_helpers/fakes.dart';

const _mnemonic =
    'abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about';
const _recipient = '0x2222222222222222222222222222222222222222';

class _FixedWalletNotifier extends WalletNotifier {
  _FixedWalletNotifier(this._address);
  final String _address;

  @override
  Future<WalletModel?> build() async =>
      WalletModel(address: _address, balance: '1000000000');

  @override
  Future<void> refresh() async {}
}

class _FixedTransactionsNotifier extends TransactionsNotifier {
  @override
  Future<TransactionsState> build() async =>
      const TransactionsState(items: [], hasMore: false, loadingMore: false);

  @override
  Future<void> refresh() async {}
}

Future<String> _pumpSendScreen(
  WidgetTester tester,
  FakeWalletRepository repository, {
  required String amount,
  bool storeMnemonic = true,
  bool expectHybridDialog = false,
  String? expectedDialogSuite,
}) async {
  final derived = await WalletSetupService().importFromMnemonic(_mnemonic);
  final storage = InMemoryKeyValueStorage();
  await storage.write(key: 'wrf_address', value: derived.address);
  await storage.write(key: 'wrf_private_key', value: derived.privateKey);
  if (storeMnemonic) {
    await storage.write(key: 'wrf_mnemonic', value: _mnemonic);
  }
  await storage.write(
    key: 'wrf_key_scheme',
    value: KeyManager.canonicalKeyScheme,
  );
  final biometric = BiometricService(
    client: FakeLocalAuthClient(authenticateResult: true),
  );
  final router = GoRouter(
    initialLocation: '/send',
    routes: [
      GoRoute(path: '/', builder: (_, _) => const SizedBox()),
      GoRoute(path: '/send', builder: (_, _) => const SendScreen()),
    ],
  );

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        walletRepositoryProvider.overrideWithValue(repository),
        walletSecureStorageProvider.overrideWithValue(
          FakeWalletSecureStorage(),
        ),
        biometricServiceProvider.overrideWithValue(biometric),
        keyManagerProvider.overrideWithValue(
          KeyManager(biometric: biometric, storage: storage),
        ),
        walletProvider.overrideWith(
          () => _FixedWalletNotifier(derived.address),
        ),
        transactionsProvider.overrideWith(_FixedTransactionsNotifier.new),
      ],
      child: MaterialApp.router(routerConfig: router),
    ),
  );
  await tester.pumpAndSettle();
  await tester.enterText(
    find.widgetWithText(TextFormField, 'Send to'),
    _recipient,
  );
  await tester.enterText(
    find.widgetWithText(TextFormField, 'Amount (WRF)'),
    amount,
  );
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pumpAndSettle();
  await tester.tap(find.widgetWithText(ElevatedButton, 'Send'));
  await tester.pumpAndSettle();
  if (find.widgetWithText(TextButton, 'Send').evaluate().isNotEmpty) {
    if (expectHybridDialog) {
      expect(
        find.textContaining(
          'Signing: Post-quantum hybrid (${expectedDialogSuite ?? 'Ed25519 + ML-DSA-65'})',
        ),
        findsOneWidget,
      );
    } else {
      expect(find.textContaining('Post-quantum hybrid'), findsNothing);
    }
    await tester.tap(find.widgetWithText(TextButton, 'Send'));
    await tester.pumpAndSettle();
  }
  return derived.address;
}

void main() {
  testWidgets(
    'upgraded ML-DSA-65 account sends via sendHybridPqTransaction and zeroizes secret keys',
    (tester) async {
      final id = List.filled(64, 'c').join();
      final derived = await WalletSetupService().importFromMnemonic(_mnemonic);
      final repository = FakeWalletRepository(
        taggedKeyStatusResult: Right(
          TaggedKeyStatus(
            address: derived.address,
            nextHeight: 62210,
            featureActiveAtNextHeight: true,
            nextNonce: 1,
            generation: 1,
            upgraded: true,
            suiteTag: CryptoSuiteId.hybridEd25519MlDsa65,
            suiteName: 'HybridEd25519MlDsa65',
            keyId: 'aa' * 32,
            classicalDisabled: true,
          ),
        ),
        sendHybridPqResult: Right({'hash': id, 'status': 'submitted'}),
      );

      await _pumpSendScreen(
        tester,
        repository,
        amount: '1',
        expectHybridDialog: true,
      );

      expect(repository.hybridSendCalls, 1);
      expect(repository.sendCalls, 0);
      expect(
        repository.lastHybridSendSuite,
        HybridPqSuite.hybridEd25519MlDsa65,
      );
      expect(find.text('Submission receipt'), findsOneWidget);
      expect(find.text(id), findsOneWidget);
      // Key material MUST be destroyed in finally once the send finishes.
      await expectLater(
        repository.lastHybridAccount!.signClassicalEd25519(
          Uint8List.fromList([1, 2, 3]),
        ),
        throwsStateError,
      );
    },
  );

  testWidgets('upgraded ML-DSA-87 account derives ML-DSA-87 hybrid signer', (
    tester,
  ) async {
    final derived = await WalletSetupService().importFromMnemonic(_mnemonic);
    final repository = FakeWalletRepository(
      taggedKeyStatusResult: Right(
        TaggedKeyStatus(
          address: derived.address,
          nextHeight: 62210,
          featureActiveAtNextHeight: true,
          nextNonce: 1,
          generation: 1,
          upgraded: true,
          suiteTag: CryptoSuiteId.hybridEd25519MlDsa87,
          suiteName: 'HybridEd25519MlDsa87',
          keyId: 'bb' * 32,
          classicalDisabled: true,
        ),
      ),
    );

    await _pumpSendScreen(
      tester,
      repository,
      amount: '1',
      expectHybridDialog: true,
      expectedDialogSuite: 'Ed25519 + ML-DSA-87',
    );

    expect(repository.hybridSendCalls, 1);
    expect(repository.sendCalls, 0);
    expect(repository.lastHybridSendSuite, HybridPqSuite.hybridEd25519MlDsa87);
  });

  testWidgets(
    'upgraded account without stored recovery phrase fails closed and never falls back to Ed25519',
    (tester) async {
      final derived = await WalletSetupService().importFromMnemonic(_mnemonic);
      final repository = FakeWalletRepository(
        taggedKeyStatusResult: Right(
          TaggedKeyStatus(
            address: derived.address,
            nextHeight: 62210,
            featureActiveAtNextHeight: true,
            nextNonce: 1,
            generation: 1,
            upgraded: true,
            suiteTag: CryptoSuiteId.hybridEd25519MlDsa65,
            suiteName: 'HybridEd25519MlDsa65',
            keyId: 'cc' * 32,
            classicalDisabled: true,
          ),
        ),
      );

      await _pumpSendScreen(
        tester,
        repository,
        amount: '1',
        storeMnemonic: false,
      );

      expect(repository.hybridSendCalls, 0);
      expect(repository.sendCalls, 0);
      expect(
        find.text('Recovery phrase required for post-quantum signing.'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'non-upgraded wallet stays on exact classical Ed25519 sendTransaction path',
    (tester) async {
      final id = List.filled(64, 'd').join();
      final repository = FakeWalletRepository(
        sendTransactionResult: Right({'hash': id, 'status': 'submitted'}),
      );

      await _pumpSendScreen(
        tester,
        repository,
        amount: '1',
        expectHybridDialog: false,
      );

      expect(repository.sendCalls, 1);
      expect(repository.hybridSendCalls, 0);
      expect(find.text('Submission receipt'), findsOneWidget);
      expect(find.text(id), findsOneWidget);
    },
  );
}
