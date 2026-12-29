import 'dart:async';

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

class _DelayedStorage implements KeyValueStorage {
  _DelayedStorage(this.backing);

  final Map<String, String> backing;
  Future<String?> Function(String key, String? value)? onRead;
  Future<void> Function(String key, String? value)? onWrite;

  @override
  Future<String?> read({required String key}) async {
    final val = backing[key];
    if (onRead != null) return onRead!(key, val);
    return val;
  }

  @override
  Future<void> write({required String key, String? value}) async {
    if (onWrite != null) {
      await onWrite!(key, value);
    }
    if (value == null) {
      backing.remove(key);
    } else {
      backing[key] = value;
    }
  }

  @override
  Future<void> deleteAll() async {
    backing.clear();
  }
}

Map<String, dynamic> _realCore4Envelope({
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

Future<({KeyManager keyManager, String address, Map<String, String> backing})>
_pumpRealPathScreen(
  WidgetTester tester, {
  required Interceptor interceptor,
  Map<String, String>? backing,
  bool seedClassical = true,
}) async {
  final derived = await WalletSetupService().importFromMnemonic(_mnemonic);
  final store = backing ?? <String, String>{};
  store['wrf_address'] = derived.address;
  store['wrf_private_key'] = derived.privateKey;
  store['wrf_mnemonic'] = _mnemonic;
  store['wrf_key_scheme'] = KeyManager.canonicalKeyScheme;
  final storage = _DelayedStorage(store);
  final biometric = BiometricService(
    client: FakeLocalAuthClient(authenticateResult: true),
  );
  final keyManager = KeyManager(biometric: biometric, storage: storage);
  if (seedClassical) {
    await keyManager.recordSigningMode(derived.address, classical: true);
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
  return (keyManager: keyManager, address: derived.address, backing: store);
}

Future<void> _submitUpgrade(WidgetTester tester, {Finder? within}) async {
  Finder findIn(Key key) => within == null
      ? find.byKey(key)
      : find.descendant(of: within, matching: find.byKey(key));
  await tester.ensureVisible(findIn(PqUpgradeNotices.allowlistTickKey));
  await tester.pumpAndSettle();
  await tester.tap(findIn(PqUpgradeNotices.allowlistTickKey));
  await tester.pumpAndSettle();
  await tester.ensureVisible(findIn(PqUpgradeNotices.nodeBondTickKey));
  await tester.pumpAndSettle();
  await tester.tap(findIn(PqUpgradeNotices.nodeBondTickKey));
  await tester.pumpAndSettle();
  await tester.ensureVisible(findIn(PqUpgradeNotices.upgradeButtonKey));
  await tester.pumpAndSettle();
  await tester.tap(findIn(PqUpgradeNotices.upgradeButtonKey));
  await tester.pumpAndSettle();
}

void main() {
  tearDown(AppNetwork.debugReset);

  test('release rule accepts ONLY 409 + TAGGED_KEY_UPGRADE_STATION_OWNER', () {
    expect(
      isDefinitePqUpgradeRefusal(
        const PqUpgradeRefusalFailure(
          code: 'TAGGED_KEY_UPGRADE_STATION_OWNER',
          statusCode: 409,
          message: 'refused',
        ),
      ),
      isTrue,
    );
    for (final status in [400, 408, 422, 429, 500, 503]) {
      expect(
        isDefinitePqUpgradeRefusal(
          PqUpgradeRefusalFailure(
            code: 'TAGGED_KEY_UPGRADE_STATION_OWNER',
            statusCode: status,
            message: 'refused',
          ),
        ),
        isFalse,
      );
    }
    for (final code in [
      'SP_STATION_OWNER_UPGRADE_REFUSED',
      'SP_TAGGED_KEY_UPGRADE_INACTIVE',
      'SP_TAGGED_KEY_UPGRADE_PAYLOAD_INVALID',
      'SP_TAGGED_KEY_UPGRADE_AUTHORIZATION',
      'SP_STATION_UPGRADED_RECIPIENT',
    ]) {
      expect(
        isDefinitePqUpgradeRefusal(
          PqUpgradeRefusalFailure(code: code, statusCode: 409, message: 'x'),
        ),
        isFalse,
      );
    }
    expect(
      isDefinitePqUpgradeRefusal(
        const ServerFailure(
          'TAGGED_KEY_UPGRADE_STATION_OWNER',
          statusCode: 409,
          code: 'TAGGED_KEY_UPGRADE_STATION_OWNER',
        ),
      ),
      isFalse,
    );
  });

  testWidgets(
    'real 409 ok=false nested TAGGED_KEY_UPGRADE_STATION_OWNER releases hold and says nothing changed',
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
    'delayed 409 after leaving the screen still releases the hold via captured manager',
    (tester) async {
      final derived = await WalletSetupService().importFromMnemonic(_mnemonic);
      final postGate = Completer<void>();
      final ctx = await _pumpRealPathScreen(
        tester,
        interceptor: _interceptorFor(
          address: derived.address,
          onPost: (o, h) {
            postGate.future.then((_) {
              h.reject(
                _badResponse(
                  o,
                  409,
                  _realCore4Envelope(
                    code: 'TAGGED_KEY_UPGRADE_STATION_OWNER',
                    message:
                        'this upgrade would disable signing for registered station owner actions',
                  ),
                ),
              );
            });
          },
        ),
      );
      await _submitUpgrade(tester);
      expect(
        await ctx.keyManager.permitsClassicalFallback(ctx.address),
        isFalse,
      );

      // Dispose the screen before the 409 reply arrives.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();

      postGate.complete();
      await tester.pumpAndSettle();

      expect(await ctx.keyManager.permitsClassicalFallback(ctx.address), isTrue);
      final restarted = KeyManager(
        biometric: BiometricService(client: FakeLocalAuthClient()),
        storage: _DelayedStorage(ctx.backing),
      );
      expect(await restarted.permitsClassicalFallback(ctx.address), isTrue);
    },
  );

  testWidgets(
    'fresh-manager restart after lost reply keeps hold and uses neutral wording',
    (tester) async {
      final derived = await WalletSetupService().importFromMnemonic(_mnemonic);
      final backing = <String, String>{};
      final first = await _pumpRealPathScreen(
        tester,
        backing: backing,
        interceptor: _interceptorFor(
          address: derived.address,
          onPost: (o, h) => h.reject(
            DioException(
              requestOptions: o,
              type: DioExceptionType.connectionError,
            ),
          ),
        ),
      );
      await _submitUpgrade(tester);
      expect(
        await first.keyManager.permitsClassicalFallback(first.address),
        isFalse,
      );
      expect(find.textContaining('Nothing was changed'), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      final restarted = await _pumpRealPathScreen(
        tester,
        backing: backing,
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
        await restarted.keyManager.permitsClassicalFallback(restarted.address),
        isFalse,
      );
      await _submitUpgrade(tester);
      expect(
        await restarted.keyManager.permitsClassicalFallback(restarted.address),
        isFalse,
      );
      expect(find.text(pqUpgradeGuardOwnerHoldRetainedError), findsOneWidget);
      expect(find.textContaining('earlier upgrade'), findsNothing);
      expect(find.textContaining('Nothing was changed'), findsNothing);
    },
  );

  testWidgets(
    'real two-screen widget test: both refused releases hold; one refused + one lost keeps hold',
    (tester) async {
      final derived = await WalletSetupService().importFromMnemonic(_mnemonic);
      for (final loseSecond in [false, true]) {
        final backing = <String, String>{};
        backing['wrf_address'] = derived.address;
        backing['wrf_private_key'] = derived.privateKey;
        backing['wrf_mnemonic'] = _mnemonic;
        backing['wrf_key_scheme'] = KeyManager.canonicalKeyScheme;
        final storage = _DelayedStorage(backing);
        final biometric = BiometricService(
          client: FakeLocalAuthClient(authenticateResult: true),
        );
        final km = KeyManager(biometric: biometric, storage: storage);
        await km.recordSigningMode(derived.address, classical: true);

        final completers = <Completer<void>>[];
        final dio = Dio(BaseOptions(baseUrl: 'https://test.invalid'));
        dio.interceptors.add(
          _interceptorFor(
            address: derived.address,
            onPost: (o, h) {
              final c = Completer<void>();
              completers.add(c);
              final idx = completers.length - 1;
              c.future.then((_) {
                if (loseSecond && idx == 1) {
                  h.reject(
                    DioException(
                      requestOptions: o,
                      type: DioExceptionType.connectionError,
                    ),
                  );
                } else {
                  h.reject(
                    _badResponse(
                      o,
                      409,
                      _realCore4Envelope(
                        code: 'TAGGED_KEY_UPGRADE_STATION_OWNER',
                        message: 'station owner',
                      ),
                    ),
                  );
                }
              });
            },
          ),
        );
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
              keyManagerProvider.overrideWithValue(km),
              walletProvider.overrideWith(
                () => _FixedWalletNotifier(derived.address),
              ),
              taggedKeyStatusProvider.overrideWith((_) => Future.value(status)),
              pqUpgradeOwnsStationProvider.overrideWith(
                (_) => Future.value(false),
              ),
            ],
            child: const MaterialApp(
              home: Row(
                children: [
                  Expanded(
                    child: PostQuantumWalletScreen(key: Key('screen-a')),
                  ),
                  Expanded(
                    child: PostQuantumWalletScreen(key: Key('screen-b')),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await _submitUpgrade(tester, within: find.byKey(const Key('screen-a')));
        await _submitUpgrade(tester, within: find.byKey(const Key('screen-b')));
        expect(completers.length, 2);

        completers[0].complete();
        await tester.pumpAndSettle();
        // While B is still in flight, hold MUST remain active.
        expect(await km.permitsClassicalFallback(derived.address), isFalse);

        completers[1].complete();
        await tester.pumpAndSettle();

        final restarted = KeyManager(
          biometric: BiometricService(client: FakeLocalAuthClient()),
          storage: _DelayedStorage(backing),
        );
        if (loseSecond) {
          expect(await km.permitsClassicalFallback(derived.address), isFalse);
          expect(
            await restarted.permitsClassicalFallback(derived.address),
            isFalse,
          );
        } else {
          expect(await km.permitsClassicalFallback(derived.address), isTrue);
          expect(
            await restarted.permitsClassicalFallback(derived.address),
            isTrue,
          );
        }
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      }
    },
  );

  for (final scenario in <({
    String name,
    int? status,
    Map<String, dynamic> body,
  })>[
    (
      name: 'ok=true malformed envelope keeps marker',
      status: 409,
      body: _realCore4Envelope(
        code: 'TAGGED_KEY_UPGRADE_STATION_OWNER',
        message: 'weird ok=true',
        ok: true,
      ),
    ),
    (
      name: 'top-level code without nested error.code keeps marker',
      status: 409,
      body: {
        'ok': false,
        'code': 'TAGGED_KEY_UPGRADE_STATION_OWNER',
        'message': 'flat',
      },
    ),
    (
      name: 'missing ok field keeps marker',
      status: 409,
      body: {
        'error': {'code': 'TAGGED_KEY_UPGRADE_STATION_OWNER', 'message': 'no ok'},
      },
    ),
    (
      name: 'string ok="false" keeps marker',
      status: 409,
      body: _realCore4Envelope(
        code: 'TAGGED_KEY_UPGRADE_STATION_OWNER',
        message: 'string ok',
        ok: 'false',
      ),
    ),
    (
      name: '422 with TAGGED_KEY_UPGRADE_STATION_OWNER keeps marker',
      status: 422,
      body: _realCore4Envelope(
        code: 'TAGGED_KEY_UPGRADE_STATION_OWNER',
        message: 'wrong status',
      ),
    ),
    (
      name: '422 SP_STATION_OWNER_UPGRADE_REFUSED keeps marker without nothing-changed claim',
      status: 422,
      body: _realCore4Envelope(
        code: 'SP_STATION_OWNER_UPGRADE_REFUSED',
        message: 'owner refused',
      ),
    ),
    (
      name: '422 SP_STATION_UPGRADED_RECIPIENT keeps marker without nothing-changed claim',
      status: 422,
      body: _realCore4Envelope(
        code: 'SP_STATION_UPGRADED_RECIPIENT',
        message: 'recipient upgraded',
      ),
    ),
    (
      name: '409 SP_TAGGED_KEY_UPGRADE_INACTIVE keeps marker',
      status: 409,
      body: _realCore4Envelope(
        code: 'SP_TAGGED_KEY_UPGRADE_INACTIVE',
        message: 'inactive',
      ),
    ),
    (
      name: 'prose-only 409 keeps marker',
      status: 409,
      body: {
        'ok': false,
        'error': {
          'code': 'OTHER',
          'message': 'mentioned TAGGED_KEY_UPGRADE_STATION_OWNER in prose',
        },
      },
    ),
    (
      name: 'null status keeps marker',
      status: null,
      body: _realCore4Envelope(
        code: 'TAGGED_KEY_UPGRADE_STATION_OWNER',
        message: 'no status',
      ),
    ),
    (
      name: '408 status keeps marker',
      status: 408,
      body: _realCore4Envelope(
        code: 'TAGGED_KEY_UPGRADE_STATION_OWNER',
        message: 'timeout status',
      ),
    ),
    (
      name: '429 status keeps marker',
      status: 429,
      body: _realCore4Envelope(
        code: 'TAGGED_KEY_UPGRADE_STATION_OWNER',
        message: 'rate limited',
      ),
    ),
    (
      name: '503 status keeps marker',
      status: 503,
      body: _realCore4Envelope(
        code: 'TAGGED_KEY_UPGRADE_STATION_OWNER',
        message: 'unavailable',
      ),
    ),
  ]) {
    testWidgets('full path: ${scenario.name}', (tester) async {
      final derived = await WalletSetupService().importFromMnemonic(_mnemonic);
      final ctx = await _pumpRealPathScreen(
        tester,
        interceptor: _interceptorFor(
          address: derived.address,
          onPost: (o, h) =>
              h.reject(_badResponse(o, scenario.status, scenario.body)),
        ),
      );
      await _submitUpgrade(tester);
      expect(
        await ctx.keyManager.permitsClassicalFallback(ctx.address),
        isFalse,
      );
      expect(find.textContaining('Nothing was changed'), findsNothing);
    });
  }

  testWidgets(
    'preflight GET 409 nested code keeps marker without nothing-changed claim',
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

  test('both refused in both orders allow sending again including after restart', () async {
    for (final reverseOrder in [false, true]) {
      const addr = '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
      final backing = <String, String>{};
      final km = KeyManager(
        biometric: BiometricService(client: FakeLocalAuthClient()),
        storage: _DelayedStorage(backing),
      );
      await km.recordSigningMode(addr, classical: true);

      final resA = await km.reserveClassicalFallback(addr);
      final resB = await km.reserveClassicalFallback(addr);
      final first = reverseOrder ? resB : resA;
      final second = reverseOrder ? resA : resB;

      expect(
        await km.clearClassicalFallbackBlockOnDefiniteRefusal(first),
        isFalse,
      );
      expect(await km.permitsClassicalFallback(addr), isFalse);
      expect(
        await km.clearClassicalFallbackBlockOnDefiniteRefusal(second),
        isTrue,
      );
      expect(await km.permitsClassicalFallback(addr), isTrue);

      final restarted = KeyManager(
        biometric: BiometricService(client: FakeLocalAuthClient()),
        storage: _DelayedStorage(backing),
      );
      expect(await restarted.permitsClassicalFallback(addr), isTrue);
    }
  });

  test('one refused and one lost stays paused including after restart', () async {
    const addr = '0x1111111111111111111111111111111111111111';
    final backing = <String, String>{};
    final km = KeyManager(
      biometric: BiometricService(client: FakeLocalAuthClient()),
      storage: _DelayedStorage(backing),
    );
    await km.recordSigningMode(addr, classical: true);

    final resA = await km.reserveClassicalFallback(addr);
    await km.reserveClassicalFallback(addr); // lost reply, never cleared

    expect(
      await km.clearClassicalFallbackBlockOnDefiniteRefusal(resA),
      isFalse,
    );
    expect(await km.permitsClassicalFallback(addr), isFalse);

    final restarted = KeyManager(
      biometric: BiometricService(client: FakeLocalAuthClient()),
      storage: _DelayedStorage(backing),
    );
    expect(await restarted.permitsClassicalFallback(addr), isFalse);
  });

  test('older unidentified legacy seen marker stays a hold', () async {
    const addr = '0x2222222222222222222222222222222222222222';
    final backing = <String, String>{
      'wrf_signing_v1:${AppNetwork.active.networkId}:${AppNetwork.active.chainId}:$addr':
          'classical',
      'wrf_signing_v1:${AppNetwork.active.networkId}:${AppNetwork.active.chainId}:$addr:upgrade':
          'seen',
    };
    final km = KeyManager(
      biometric: BiometricService(client: FakeLocalAuthClient()),
      storage: _DelayedStorage(backing),
    );
    final res = await km.reserveClassicalFallback(addr);
    expect(
      await km.clearClassicalFallbackBlockOnDefiniteRefusal(res),
      isFalse,
    );
    expect(await km.permitsClassicalFallback(addr), isFalse);
  });

  test('failed reserve write retires its own claim so sending remains allowed', () async {
    const addr = '0x3333333333333333333333333333333333333333';
    final backing = <String, String>{};
    final storage = _DelayedStorage(backing);
    final km = KeyManager(
      biometric: BiometricService(client: FakeLocalAuthClient()),
      storage: storage,
    );
    await km.recordSigningMode(addr, classical: true);

    storage.onWrite = (k, v) async {
      if (k.endsWith(':upgrade')) throw Exception('disk full');
    };
    await expectLater(km.reserveClassicalFallback(addr), throwsException);
    storage.onWrite = null;
    expect(await km.permitsClassicalFallback(addr), isTrue);
  });

  test(
    'observation racing delayed delete writes separate durable upgraded key so kill in gap stays blocked',
    () async {
      const addr = '0xbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
      final backing = <String, String>{};
      final storage = _DelayedStorage(backing);
      final km = KeyManager(
        biometric: BiometricService(client: FakeLocalAuthClient()),
        storage: storage,
      );
      await km.recordSigningMode(addr, classical: true);
      final res = await km.reserveClassicalFallback(addr);

      final deleteStarted = Completer<void>();
      final allowDeleteFinish = Completer<void>();
      storage.onWrite = (k, v) async {
        if (k.endsWith(':upgrade') && v == null) {
          deleteStarted.complete();
          await allowDeleteFinish.future;
        }
      };

      final clearFuture = km.clearClassicalFallbackBlockOnDefiniteRefusal(res);
      await deleteStarted.future;

      // Observation writes dedicated :upgraded key durably before delete completes.
      await km.recordSigningMode(addr, classical: false);
      expect(
        backing.entries.any(
          (e) => e.key.endsWith(':upgraded') && e.value == '1',
        ),
        isTrue,
      );

      // Even if the delete finishes and process dies immediately after, restart stays blocked.
      allowDeleteFinish.complete();
      expect(await clearFuture, isFalse);
      expect(await km.permitsClassicalFallback(addr), isFalse);

      final restarted = KeyManager(
        biometric: BiometricService(client: FakeLocalAuthClient()),
        storage: _DelayedStorage(backing),
      );
      expect(await restarted.permitsClassicalFallback(addr), isFalse);
    },
  );

  test('storage read/write errors during clear and network switch keep hold', () async {
    const addr = '0xcccccccccccccccccccccccccccccccccccccccc';
    final backing = <String, String>{};
    final storage = _DelayedStorage(backing);
    final km = KeyManager(
      biometric: BiometricService(client: FakeLocalAuthClient()),
      storage: storage,
    );
    await km.recordSigningMode(addr, classical: true);
    final res = await km.reserveClassicalFallback(addr);

    storage.onRead = (k, v) async => throw Exception('read error');
    expect(await km.clearClassicalFallbackBlockOnDefiniteRefusal(res), isFalse);
    expect(await km.permitsClassicalFallback(addr), isFalse);

    storage.onRead = null;
    storage.onWrite = (k, v) async => throw Exception('write error');
    expect(await km.clearClassicalFallbackBlockOnDefiniteRefusal(res), isFalse);
    expect(await km.permitsClassicalFallback(addr), isFalse);

    storage.onWrite = null;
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
    const addr2 = '0xeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee';
    await km.recordSigningMode(addr2, classical: true);
    final r2 = await km.reserveClassicalFallback(addr2);
    AppNetwork.debugOverride(catalog, saved: 'mainnet');
    expect(await km.clearClassicalFallbackBlockOnDefiniteRefusal(r2), isFalse);
    AppNetwork.debugOverride(catalog, saved: 'testnet');
    expect(await km.permitsClassicalFallback(addr2), isFalse);
  });
}
