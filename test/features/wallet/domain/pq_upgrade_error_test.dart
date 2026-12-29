import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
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

Map<String, dynamic> _core4Envelope({
  required String code,
  required String message,
  Object? ok = false,
}) => {
  'ok': ok,
  'data': null,
  'error': {'code': code, 'message': message, 'correlation_id': null},
  'meta': {'request_id': 'req-test', 'api_version': 'v1'},
};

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
  required void Function(RequestOptions o, RequestInterceptorHandler h) onPost,
}) {
  return InterceptorsWrapper(
    onRequest: (options, handler) {
      if (options.method == 'GET') {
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

Future<({KeyManager keyManager, String address})> _pumpRealPathScreen(
  WidgetTester tester, {
  required Interceptor interceptor,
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
  return (keyManager: keyManager, address: derived.address);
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

void main() {
  testWidgets(
    'real 409 ok=false nested TAGGED_KEY_UPGRADE_STATION_OWNER shows plain message and leaves marker blocked as on main',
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
              _core4Envelope(
                code: 'TAGGED_KEY_UPGRADE_STATION_OWNER',
                message:
                    'this upgrade would disable signing for registered station owner actions',
              ),
            ),
          ),
        ),
      );
      await _submitUpgrade(tester);
      expect(find.text(pqUpgradeGuardOwnerError), findsOneWidget);
      expect(
        find.textContaining('TAGGED_KEY_UPGRADE_STATION_OWNER'),
        findsNothing,
      );
      // Marker stays blocked as on main.
      expect(
        await ctx.keyManager.permitsClassicalFallback(ctx.address),
        isFalse,
      );
    },
  );

  for (final scenario in <({
    String name,
    void Function(RequestOptions o, RequestInterceptorHandler h) onPost,
  })>[
    (
      name: 'ok=true malformed envelope',
      onPost: (o, h) => h.reject(
        _badResponse(
          o,
          409,
          _core4Envelope(
            code: 'TAGGED_KEY_UPGRADE_STATION_OWNER',
            message: 'malformed ok=true',
            ok: true,
          ),
        ),
      ),
    ),
    (
      name: 'top-level code without nested error.code',
      onPost: (o, h) => h.reject(
        _badResponse(o, 409, {
          'ok': false,
          'code': 'TAGGED_KEY_UPGRADE_STATION_OWNER',
          'message': 'flat code',
        }),
      ),
    ),
    (
      name: '422 status',
      onPost: (o, h) => h.reject(
        _badResponse(
          o,
          422,
          _core4Envelope(
            code: 'TAGGED_KEY_UPGRADE_STATION_OWNER',
            message: 'wrong status',
          ),
        ),
      ),
    ),
    (
      name: '429 status',
      onPost: (o, h) => h.reject(
        _badResponse(
          o,
          429,
          _core4Envelope(
            code: 'TAGGED_KEY_UPGRADE_STATION_OWNER',
            message: 'rate limited',
          ),
        ),
      ),
    ),
    (
      name: '503 status',
      onPost: (o, h) => h.reject(
        _badResponse(
          o,
          503,
          _core4Envelope(
            code: 'TAGGED_KEY_UPGRADE_STATION_OWNER',
            message: 'server error',
          ),
        ),
      ),
    ),
    (
      name: 'receiveTimeout',
      onPost: (o, h) => h.reject(
        DioException(requestOptions: o, type: DioExceptionType.receiveTimeout),
      ),
    ),
    (
      name: 'prose-only 409',
      onPost: (o, h) => h.reject(
        _badResponse(o, 409, {
          'ok': false,
          'error': {
            'code': 'OTHER',
            'message': 'mentioned TAGGED_KEY_UPGRADE_STATION_OWNER in prose',
          },
        }),
      ),
    ),
  ]) {
    testWidgets('does not show owner refusal message on ${scenario.name}', (
      tester,
    ) async {
      final derived = await WalletSetupService().importFromMnemonic(_mnemonic);
      final ctx = await _pumpRealPathScreen(
        tester,
        interceptor: _interceptorFor(
          address: derived.address,
          onPost: scenario.onPost,
        ),
      );
      await _submitUpgrade(tester);
      expect(find.text(pqUpgradeGuardOwnerError), findsNothing);
      expect(find.textContaining('Nothing was changed'), findsNothing);
      expect(
        await ctx.keyManager.permitsClassicalFallback(ctx.address),
        isFalse,
      );
    });
  }
}
