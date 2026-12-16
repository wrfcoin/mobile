import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';
import 'package:go_router/go_router.dart';
import 'package:wrfcoin_mobile/core/errors/failures.dart';
import 'package:wrfcoin_mobile/core/network/app_network.dart';
import 'package:wrfcoin_mobile/features/wallet/data/datasources/wallet_remote_datasource.dart';
import 'package:wrfcoin_mobile/features/wallet/data/models/tagged_key_status.dart';
import 'package:wrfcoin_mobile/features/wallet/data/models/wallet_model.dart';
import 'package:wrfcoin_mobile/features/wallet/data/repositories/wallet_repository_impl.dart';
import 'package:wrfcoin_mobile/features/wallet/domain/repositories/wallet_repository.dart';
import 'package:wrfcoin_mobile/features/wallet/presentation/providers/transactions_provider.dart';
import 'package:wrfcoin_mobile/features/wallet/presentation/providers/wallet_provider.dart';
import 'package:wrfcoin_mobile/features/wallet/presentation/screens/send_screen.dart';
import 'package:wrfcoin_mobile/services/auth/biometric_service.dart';
import 'package:wrfcoin_mobile/services/crypto/key_manager.dart';
import 'package:wrfcoin_mobile/services/crypto/pq_hybrid.dart';
import 'package:wrfcoin_mobile/services/crypto/wallet_secure_storage.dart';
import 'package:wrfcoin_mobile/services/crypto/wallet_setup_service.dart';

import '../../../../test_helpers/fakes.dart';
import '../../../../test_helpers/signing_networks.dart';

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
  WalletRepository repository, {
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

// Only HTTP is simulated. Compare the actual UTF-8 sent by Dio, including
// field order, decimal strings, auth key and deterministic signature.
class _Wire implements HttpClientAdapter {
  final posts = <List<int>>[];
  int statusReads = 0;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    Object response;
    if (options.method == 'GET' && options.path.endsWith('/tagged-key')) {
      statusReads++;
      response = {
        'address': options.path.split('/')[2],
        'feature_active_at_next_height': true,
        'upgraded': false,
        'classical_disabled': false,
        'next_height': 100,
        'next_nonce': 0,
      };
    } else if (options.method == 'GET' && options.path.endsWith('/nonce')) {
      response = {
        'nonce': '3',
        'transfer_fee': {
          'active': false,
          'scheduled': false,
          'base_units': '0',
        },
      };
    } else if (options.method == 'POST' && options.path == '/wallet/send') {
      posts.add(await requestStream!.expand((chunk) => chunk).toList());
      response = {'hash': 'd' * 64, 'status': 'submitted'};
    } else {
      throw StateError('Unexpected wallet route');
    }
    return ResponseBody.fromString(
      jsonEncode(response),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }
}

Future<String> _keyId(HybridPqSuite suite) async {
  final account = await HybridPqAccount.deriveFromMnemonic(
    _mnemonic,
    suite: suite,
  );
  try {
    return pqBytesToHex(account.keyId);
  } finally {
    account.destroy();
  }
}

void main() {
  tearDown(AppNetwork.debugReset);
  // Independently generated from the public BIP39 test vector with Python
  // hashlib + cryptography Ed25519, and checked against pre-PQ main.
  for (final network in WrfNetwork.values) {
    testWidgets('classical golden bytes on ${network.name}', (tester) async {
      AppNetwork.debugOverride(signingNetworks, saved: network.name);
      final wire = _Wire();
      final repo = WalletRepositoryImpl(
        WalletRemoteDataSource(Dio()..httpClientAdapter = wire),
      );
      await _pumpSendScreen(tester, repo, amount: '1.5');
      final golden = File('test/fixtures/ed25519-send-${network.name}.json')
          .readAsBytesSync();
      expect(wire.posts, hasLength(1));
      expect(wire.posts.single, orderedEquals(golden));
      expect(wire.statusReads, 1);
    });
  }

  testWidgets(
    'unavailable status never selects classical signing on a transient error',
    (tester) async {
      final repo = FakeWalletRepository(
        taggedKeyStatusResult: const Left(
          ServerFailure('Unavailable', statusCode: 503),
        ),
      );
      await _pumpSendScreen(tester, repo, amount: '1');
      expect(repo.sendCalls, 0);
      expect(repo.hybridSendCalls, 0);
      expect(
        find.textContaining('Could not confirm the signing mode'),
        findsOneWidget,
      );
    },
  );

  testWidgets('a different registered hybrid key stops the send', (
    tester,
  ) async {
    final derived = await WalletSetupService().importFromMnemonic(_mnemonic);
    final repo = FakeWalletRepository(
      taggedKeyStatusResult: Right(
        TaggedKeyStatus(
          address: derived.address,
          nextHeight: 1,
          featureActiveAtNextHeight: true,
          nextNonce: 1,
          generation: 1,
          upgraded: true,
          suiteTag: CryptoSuiteId.hybridEd25519MlDsa65,
          keyId: 'ab' * 32,
          classicalDisabled: true,
        ),
      ),
    );
    await _pumpSendScreen(tester, repo, amount: '1');
    expect(repo.sendCalls, 0);
    expect(repo.hybridSendCalls, 0);
    expect(
      find.textContaining('does not match the registered key'),
      findsOneWidget,
    );
  });

  testWidgets('unknown upgraded suite is refused before signing', (
    tester,
  ) async {
    final derived = await WalletSetupService().importFromMnemonic(_mnemonic);
    final repo = FakeWalletRepository(
      taggedKeyStatusResult: Right(
        TaggedKeyStatus(
          address: derived.address,
          nextHeight: 1,
          featureActiveAtNextHeight: true,
          nextNonce: 1,
          generation: 1,
          upgraded: true,
          suiteTag: 255,
          classicalDisabled: true,
        ),
      ),
    );
    await _pumpSendScreen(tester, repo, amount: '1');
    expect(repo.sendCalls, 0);
    expect(repo.hybridSendCalls, 0);
    expect(find.textContaining('Unsupported signing mode'), findsOneWidget);
  });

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
            keyId: await _keyId(HybridPqSuite.hybridEd25519MlDsa65),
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
          keyId: await _keyId(HybridPqSuite.hybridEd25519MlDsa87),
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
