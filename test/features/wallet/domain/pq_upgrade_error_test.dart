import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wrfcoin_mobile/core/errors/failures.dart';
import 'package:wrfcoin_mobile/core/network/app_network.dart';
import 'package:wrfcoin_mobile/features/wallet/data/datasources/wallet_remote_datasource.dart';
import 'package:wrfcoin_mobile/features/wallet/data/models/tagged_key_status.dart';
import 'package:wrfcoin_mobile/features/wallet/data/models/wallet_model.dart';
import 'package:wrfcoin_mobile/features/wallet/data/repositories/wallet_repository_impl.dart';
import 'package:wrfcoin_mobile/features/wallet/domain/pq_upgrade_notice.dart';
import 'package:wrfcoin_mobile/features/wallet/presentation/providers/pq_signing_provider.dart';
import 'package:wrfcoin_mobile/features/wallet/presentation/providers/wallet_provider.dart';
import 'package:wrfcoin_mobile/features/wallet/presentation/screens/post_quantum_wallet_screen.dart';
import 'package:wrfcoin_mobile/features/wallet/presentation/widgets/pq_upgrade_notices.dart';
import 'package:wrfcoin_mobile/services/auth/biometric_service.dart';
import 'package:wrfcoin_mobile/services/crypto/key_manager.dart';
import 'package:wrfcoin_mobile/services/crypto/wallet_setup_service.dart';

import '../../../test_helpers/fakes.dart';

const _mnemonic =
    'abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about';

class _FixedWalletNotifier extends WalletNotifier {
  _FixedWalletNotifier(this._address);
  final String _address;

  @override
  Future<WalletModel?> build() async =>
      WalletModel(address: _address, balance: '1000000000');

  @override
  Future<void> refresh() async {}
}

Map<String, dynamic> _realCore4Envelope({
  required String code,
  required String message,
}) => {
  'ok': false,
  'data': null,
  'error': {'code': code, 'message': message, 'correlation_id': null},
  'meta': {'request_id': 'req-test', 'api_version': 'v1'},
};

Future<({KeyManager keyManager, String address, InMemoryKeyValueStorage storage})>
_pumpRealPathScreen(
  WidgetTester tester, {
  required Interceptor interceptor,
  bool priorAmbiguousHold = false,
  bool priorObservedUpgrade = false,
}) async {
  final derived = await WalletSetupService().importFromMnemonic(_mnemonic);
  final storage = InMemoryKeyValueStorage();
  await storage.write(key: 'wrf_address', value: derived.address);
  await storage.write(key: 'wrf_private_key', value: derived.privateKey);
  await storage.write(key: 'wrf_mnemonic', value: _mnemonic);
  await storage.write(
    key: 'wrf_key_scheme',
    value: KeyManager.canonicalKeyScheme,
  );
  final biometric = BiometricService(
    client: FakeLocalAuthClient(authenticateResult: true),
  );
  final keyManager = KeyManager(biometric: biometric, storage: storage);
  await keyManager.recordSigningMode(derived.address, classical: true);
  if (priorAmbiguousHold) {
    await keyManager.blockClassicalFallback(derived.address);
  }
  if (priorObservedUpgrade) {
    await keyManager.recordSigningMode(derived.address, classical: false);
  }

  final dio = Dio(BaseOptions(baseUrl: 'https://test.invalid'));
  dio.interceptors.add(interceptor);
  final repo = WalletRepositoryImpl(WalletRemoteDataSource(dio));

  final status = TaggedKeyStatus(
    address: derived.address,
    nextHeight: 62205,
    featureActiveAtNextHeight: true,
    nextNonce: 0,
    generation: 0,
    upgraded: false,
    classicalDisabled: false,
  );

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        walletRepositoryProvider.overrideWithValue(repo),
        biometricServiceProvider.overrideWithValue(biometric),
        keyManagerProvider.overrideWithValue(keyManager),
        walletProvider.overrideWith(
          () => _FixedWalletNotifier(derived.address),
        ),
        taggedKeyStatusProvider.overrideWith((_) => Future.value(status)),
        pqUpgradeOwnsStationProvider.overrideWith((_) => Future.value(false)),
      ],
      child: const MaterialApp(home: PostQuantumWalletScreen()),
    ),
  );
  await tester.pumpAndSettle();
  return (keyManager: keyManager, address: derived.address, storage: storage);
}

Future<void> _submitUpgrade(WidgetTester tester) async {
  await tester.ensureVisible(find.byKey(PqUpgradeNotices.allowlistTickKey));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(PqUpgradeNotices.allowlistTickKey));
  await tester.pumpAndSettle();
  await tester.ensureVisible(find.byKey(PqUpgradeNotices.nodeBondTickKey));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(PqUpgradeNotices.nodeBondTickKey));
  await tester.pumpAndSettle();
  await tester.ensureVisible(find.byKey(PqUpgradeNotices.upgradeButtonKey));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(PqUpgradeNotices.upgradeButtonKey));
  await tester.pumpAndSettle();
}

Map<String, dynamic> _statusJson(String address) => {
  'address': address,
  'next_height': 62205,
  'feature_active_at_next_height': true,
  'next_nonce': 0,
  'generation': 0,
  'upgraded': false,
  'classical_disabled': false,
};

InterceptorsWrapper _interceptorFor({
  required String address,
  DioException Function(RequestOptions o)? onGet,
  required void Function(RequestOptions o, RequestInterceptorHandler h) onPost,
}) {
  return InterceptorsWrapper(
    onRequest: (options, handler) {
      if (options.method == 'GET') {
        if (onGet != null) {
          handler.reject(onGet(options));
          return;
        }
        handler.resolve(
          Response(
            requestOptions: options,
            statusCode: 200,
            data: _statusJson(address),
          ),
        );
        return;
      }
      onPost(options, handler);
    },
  );
}

DioException _badResponse(
  RequestOptions options,
  int? statusCode,
  Map<String, dynamic> body,
) {
  return DioException(
    requestOptions: options,
    type: DioExceptionType.badResponse,
    response: Response(
      requestOptions: options,
      statusCode: statusCode,
      data: body,
    ),
  );
}

void main() {
  tearDown(AppNetwork.debugReset);

  test('typed refusal check rejects all untyped or non-409/422 failures', () {
    for (final code in definitePqUpgradeRefusalCodes) {
      expect(
        isDefinitePqUpgradeRefusal(
          PqUpgradeRefusalFailure(
            code: code,
            statusCode: 409,
            message: 'refused',
          ),
        ),
        isTrue,
      );
      expect(
        isDefinitePqUpgradeRefusal(
          PqUpgradeRefusalFailure(
            code: code,
            statusCode: 422,
            message: 'refused',
          ),
        ),
        isTrue,
      );
      expect(
        isDefinitePqUpgradeRefusal(ServerFailure(code, statusCode: 409)),
        isFalse,
      );
      expect(
        isDefinitePqUpgradeRefusal(
          ServerFailure('prose', statusCode: 409, code: code),
        ),
        isFalse,
      );
      expect(
        isDefinitePqUpgradeRefusal(
          PqUpgradeRefusalFailure(
            code: code,
            statusCode: 408,
            message: 'refused',
          ),
        ),
        isFalse,
      );
      expect(
        isDefinitePqUpgradeRefusal(
          PqUpgradeRefusalFailure(
            code: code,
            statusCode: 429,
            message: 'refused',
          ),
        ),
        isFalse,
      );
      expect(
        isDefinitePqUpgradeRefusal(
          PqUpgradeRefusalFailure(
            code: code,
            statusCode: 500,
            message: 'refused',
          ),
        ),
        isFalse,
      );
      expect(isDefinitePqUpgradeRefusal(NetworkFailure(code)), isFalse);
    }
  });

  testWidgets(
    'real 409 TAGGED_KEY_UPGRADE_STATION_OWNER through full screen path releases block and explains clearly',
    (tester) async {
      final derived = await WalletSetupService().importFromMnemonic(_mnemonic);
      final ctx = await _pumpRealPathScreen(
        tester,
        interceptor: _interceptorFor(
          address: derived.address,
          onPost: (o, h) => h.reject(
            _badResponse(
              o,
              409,
              _realCore4Envelope(
                code: 'TAGGED_KEY_UPGRADE_STATION_OWNER',
                message:
                    'this upgrade would disable signing for registered station owner actions',
              ),
            ),
          ),
        ),
      );
      expect(await ctx.keyManager.permitsClassicalFallback(ctx.address), isTrue);
      await _submitUpgrade(tester);
      expect(await ctx.keyManager.permitsClassicalFallback(ctx.address), isTrue);
      expect(find.text(pqUpgradeGuardOwnerError), findsOneWidget);
      expect(
        find.textContaining('TAGGED_KEY_UPGRADE_STATION_OWNER'),
        findsNothing,
      );
    },
  );

  testWidgets(
    'real 422 SP_STATION_OWNER_UPGRADE_REFUSED through full screen path releases block',
    (tester) async {
      final derived = await WalletSetupService().importFromMnemonic(_mnemonic);
      final ctx = await _pumpRealPathScreen(
        tester,
        interceptor: _interceptorFor(
          address: derived.address,
          onPost: (o, h) => h.reject(
            _badResponse(
              o,
              422,
              _realCore4Envelope(
                code: 'SP_STATION_OWNER_UPGRADE_REFUSED',
                message: 'owner upgrade refused',
              ),
            ),
          ),
        ),
      );
      await _submitUpgrade(tester);
      expect(await ctx.keyManager.permitsClassicalFallback(ctx.address), isTrue);
      expect(find.text(pqUpgradeGuardOwnerError), findsOneWidget);
    },
  );

  testWidgets(
    'earlier ambiguous hold stays blocked even after a later real 409 refusal',
    (tester) async {
      final derived = await WalletSetupService().importFromMnemonic(_mnemonic);
      final ctx = await _pumpRealPathScreen(
        tester,
        priorAmbiguousHold: true,
        interceptor: _interceptorFor(
          address: derived.address,
          onPost: (o, h) => h.reject(
            _badResponse(
              o,
              409,
              _realCore4Envelope(
                code: 'TAGGED_KEY_UPGRADE_STATION_OWNER',
                message:
                    'this upgrade would disable signing for registered station owner actions',
              ),
            ),
          ),
        ),
      );
      expect(
        await ctx.keyManager.permitsClassicalFallback(ctx.address),
        isFalse,
      );
      await _submitUpgrade(tester);
      expect(
        await ctx.keyManager.permitsClassicalFallback(ctx.address),
        isFalse,
      );
      expect(find.text(pqUpgradeGuardOwnerError), findsOneWidget);
    },
  );

  testWidgets(
    'preflight GET 409 with refusal code never releases block or says nothing changed',
    (tester) async {
      final derived = await WalletSetupService().importFromMnemonic(_mnemonic);
      final ctx = await _pumpRealPathScreen(
        tester,
        interceptor: _interceptorFor(
          address: derived.address,
          onGet: (o) => _badResponse(
            o,
            409,
            _realCore4Envelope(
              code: 'TAGGED_KEY_UPGRADE_STATION_OWNER',
              message: 'preflight refusal',
            ),
          ),
          onPost: (o, h) => fail('POST must not be sent after GET failure'),
        ),
      );
      await _submitUpgrade(tester);
      expect(
        await ctx.keyManager.permitsClassicalFallback(ctx.address),
        isFalse,
      );
      expect(find.textContaining('Nothing was changed'), findsNothing);
    },
  );

  for (final scenario in <({
    String name,
    void Function(RequestOptions o, RequestInterceptorHandler h) onPost,
    String? mustNotShow,
  })>[
    (
      name: 'matching prose without structured code keeps block',
      onPost: (o, h) => h.reject(
        _badResponse(o, 409, {
          'message': 'proxy saw TAGGED_KEY_UPGRADE_STATION_OWNER in text',
        }),
      ),
      mustNotShow: 'Nothing was changed',
    ),
    (
      name: 'null status keeps block',
      onPost: (o, h) => h.reject(
        _badResponse(
          o,
          null,
          _realCore4Envelope(
            code: 'TAGGED_KEY_UPGRADE_STATION_OWNER',
            message: 'unknown status',
          ),
        ),
      ),
      mustNotShow: 'Nothing was changed',
    ),
    (
      name: '408 timeout status with code keeps block',
      onPost: (o, h) => h.reject(
        _badResponse(
          o,
          408,
          _realCore4Envelope(
            code: 'TAGGED_KEY_UPGRADE_STATION_OWNER',
            message: 'request timeout',
          ),
        ),
      ),
      mustNotShow: 'Nothing was changed',
    ),
    (
      name: '429 rate limit with code keeps block',
      onPost: (o, h) => h.reject(
        _badResponse(
          o,
          429,
          _realCore4Envelope(
            code: 'TAGGED_KEY_UPGRADE_STATION_OWNER',
            message: 'rate limited',
          ),
        ),
      ),
      mustNotShow: 'Nothing was changed',
    ),
    (
      name: '503 server error with code keeps block',
      onPost: (o, h) => h.reject(
        _badResponse(
          o,
          503,
          _realCore4Envelope(
            code: 'TAGGED_KEY_UPGRADE_STATION_OWNER',
            message: 'node busy',
          ),
        ),
      ),
      mustNotShow: 'Nothing was changed',
    ),
    (
      name: 'receiveTimeout keeps block',
      onPost: (o, h) => h.reject(
        DioException(requestOptions: o, type: DioExceptionType.receiveTimeout),
      ),
      mustNotShow: 'Nothing was changed',
    ),
    (
      name: 'lost reply (connectionError) keeps block',
      onPost: (o, h) => h.reject(
        DioException(requestOptions: o, type: DioExceptionType.connectionError),
      ),
      mustNotShow: 'Nothing was changed',
    ),
  ]) {
    testWidgets('full screen path: ${scenario.name}', (tester) async {
      final derived = await WalletSetupService().importFromMnemonic(_mnemonic);
      final ctx = await _pumpRealPathScreen(
        tester,
        interceptor: _interceptorFor(
          address: derived.address,
          onPost: scenario.onPost,
        ),
      );
      await _submitUpgrade(tester);
      expect(
        await ctx.keyManager.permitsClassicalFallback(ctx.address),
        isFalse,
      );
      if (scenario.mustNotShow != null) {
        expect(find.textContaining(scenario.mustNotShow!), findsNothing);
      }
    });
  }

  test('newer attempt, observed upgrade, and network switch each prevent stale release', () async {
    const addr = '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    final km = KeyManager(
      biometric: BiometricService(client: FakeLocalAuthClient()),
      storage: InMemoryKeyValueStorage(),
    );
    await km.recordSigningMode(addr, classical: true);

    // Overlapping newer attempt blocks release of older reservation.
    final first = await km.reserveClassicalFallback(addr);
    final second = await km.reserveClassicalFallback(addr);
    expect(
      await km.clearClassicalFallbackBlockOnDefiniteRefusal(first),
      isFalse,
    );
    expect(await km.permitsClassicalFallback(addr), isFalse);
    expect(
      await km.clearClassicalFallbackBlockOnDefiniteRefusal(second),
      isFalse, // second saw first's hold
    );
    expect(await km.permitsClassicalFallback(addr), isFalse);

    // Observed upgrade permanently blocks release.
    const addr2 = '0xbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
    await km.recordSigningMode(addr2, classical: true);
    final r2 = await km.reserveClassicalFallback(addr2);
    await km.recordSigningMode(addr2, classical: false);
    expect(await km.clearClassicalFallbackBlockOnDefiniteRefusal(r2), isFalse);
    expect(await km.permitsClassicalFallback(addr2), isFalse);

    // Network switch mid-flight prevents release of original reservation.
    final catalog = NetworkCatalog(
      testnet: const NetworkProfile(
        network: WrfNetwork.testnet,
        chainId: '888',
        apiBaseUrl: 'https://testnet.invalid',
      ),
      mainnet: const NetworkProfile(
        network: WrfNetwork.mainnet,
        chainId: '111',
        apiBaseUrl: 'https://mainnet.invalid',
      ),
      defaultNetwork: WrfNetwork.testnet,
    );
    AppNetwork.debugOverride(catalog, saved: 'testnet');
    const addr3 = '0xcccccccccccccccccccccccccccccccccccccccc';
    await km.recordSigningMode(addr3, classical: true);
    final r3 = await km.reserveClassicalFallback(addr3);
    AppNetwork.debugOverride(catalog, saved: 'mainnet');
    expect(await km.clearClassicalFallbackBlockOnDefiniteRefusal(r3), isFalse);
    AppNetwork.debugOverride(catalog, saved: 'testnet');
    expect(await km.permitsClassicalFallback(addr3), isFalse);
  });
}
