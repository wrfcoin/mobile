import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wrfcoin_mobile/core/network/app_network.dart';
import 'package:wrfcoin_mobile/services/api/api_client.dart';
import 'package:wrfcoin_mobile/services/auth/biometric_service.dart';
import 'package:wrfcoin_mobile/services/crypto/key_manager.dart';

import '../../test_helpers/fakes.dart';
import '../../test_helpers/signing_networks.dart';

const _address = '0x1234567890abcdef1234567890abcdef12345678';

/// Records what each request carried, and answers with [answer].
class _Server implements HttpClientAdapter {
  _Server(this.answer);
  final (int, Object) Function(RequestOptions) answer;
  final bearer = <Object?>[];
  final bodies = <Object?>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    bearer.add(options.headers['Authorization']);
    bodies.add(options.data);
    final (status, body) = answer(options);
    return ResponseBody.fromString(
      jsonEncode(body),
      status,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late InMemoryKeyValueStorage storage;
  late KeyManager keys;

  setUp(() async {
    AppNetwork.debugOverride(signingNetworks, saved: 'testnet');
    storage = InMemoryKeyValueStorage();
    await storage.write(key: 'wrf_address', value: _address);
    await storage.write(key: 'wrf_private_key', value: 'test-private-key');
    await storage.write(
      key: 'wrf_key_scheme',
      value: KeyManager.canonicalKeyScheme,
    );
    keys = KeyManager(
      biometric: BiometricService(client: FakeLocalAuthClient()),
      storage: storage,
    );
  });
  tearDown(AppNetwork.debugReset);

  Future<void> signIn(String name, {int seconds = 3600}) =>
      keys.storeAuthSession(
        jwt: '$name-access',
        refreshToken: '$name-refresh',
        expiresInSeconds: seconds,
        walletScheme: KeyManager.ed25519AuthScheme,
      );

  /// A client for the active network, its API and auth requests recorded.
  (ApiClient, _Server api, _Server auth) client({
    (int, Object) Function(RequestOptions)? auth,
  }) {
    final authServer = _Server(auth ?? (_) => (500, {}));
    final apiServer = _Server((_) => (200, {}));
    final authDio = Dio(BaseOptions(baseUrl: 'https://auth.example.org/api'))
      ..httpClientAdapter = authServer;
    final api = ApiClient(
      keyManager: keys,
      authDio: authDio,
      refreshSettle: () async {},
    );
    api.dio.httpClientAdapter = apiServer;
    return (api, apiServer, authServer);
  }

  test('a testnet session is used on testnet only', () async {
    await signIn('testnet');
    AppNetwork.activate('mainnet');

    final (api, requests, auth) = client();
    await api.dio.get<dynamic>('/anything');
    expect(requests.bearer, [null]);
    expect(auth.bodies, isEmpty);
    expect(await api.ensureWalletSession(), isFalse);
    expect(await keys.hasAuthSession(), isFalse);
    expect(await keys.getAuthToken(), isNull);
    expect(await keys.getRefreshToken(), isNull);
    expect(await keys.getAuthWalletScheme(), isNull);

    // Control: on testnet the same request carries it.
    AppNetwork.activate('testnet');
    final (testnetApi, testnetRequests, _) = client();
    await testnetApi.dio.get<dynamic>('/anything');
    expect(testnetRequests.bearer, ['Bearer testnet-access']);
  });

  test('an expired testnet session is renewed on testnet only', () async {
    await signIn('testnet', seconds: 0);
    AppNetwork.activate('mainnet');
    final (api, requests, auth) = client();
    await api.dio.get<dynamic>('/anything');
    expect(requests.bearer, [null]);
    expect(auth.bodies, isEmpty);
  });

  test('both networks stay signed in, each with its own tokens', () async {
    await signIn('testnet');
    AppNetwork.activate('mainnet');
    await signIn('mainnet');
    expect(await keys.getAuthToken(), 'mainnet-access');
    expect(await keys.getRefreshToken(), 'mainnet-refresh');
    AppNetwork.activate('testnet');
    expect(await keys.getAuthToken(), 'testnet-access');
    expect(await keys.getRefreshToken(), 'testnet-refresh');
  });

  test('renewing on one network leaves the other alone', () async {
    await signIn('testnet');
    AppNetwork.activate('mainnet');
    await signIn('mainnet', seconds: 0);
    final (api, requests, auth) = client(
      auth: (_) => (
        200,
        {'jwt': 'renewed', 'refreshToken': 'rotated', 'expiresIn': 900},
      ),
    );
    await api.dio.get<dynamic>('/anything');
    expect(auth.bodies, [
      {'refreshToken': 'mainnet-refresh'},
    ]);
    expect(requests.bearer, ['Bearer renewed']);
    expect(await keys.getRefreshToken(), 'rotated');

    AppNetwork.activate('testnet');
    expect(await keys.getAuthToken(), 'testnet-access');
    expect(await keys.getRefreshToken(), 'testnet-refresh');
  });

  test('a refused renewal signs out of that network only', () async {
    await signIn('testnet');
    AppNetwork.activate('mainnet');
    await signIn('mainnet', seconds: 0);
    final (api, _, _) = client(auth: (_) => (401, {}));
    await api.dio.get<dynamic>('/anything');
    expect(await keys.hasAuthSession(), isFalse);

    AppNetwork.activate('testnet');
    expect(await keys.getAuthToken(), 'testnet-access');
    expect(await keys.getRefreshToken(), 'testnet-refresh');
  });

  test('signing out on testnet leaves mainnet signed in', () async {
    await signIn('testnet');
    AppNetwork.activate('mainnet');
    await signIn('mainnet');
    AppNetwork.activate('testnet');
    await keys.clearAuthSession();
    expect(await keys.hasAuthSession(), isFalse);
    AppNetwork.activate('mainnet');
    expect(await keys.getAuthToken(), 'mainnet-access');
    expect(await keys.getAuthWalletScheme(), KeyManager.ed25519AuthScheme);
  });

  test('a session saved by an earlier version is a testnet session', () async {
    final expires = DateTime.utc(2100).millisecondsSinceEpoch;
    await storage.write(key: 'wrf_jwt', value: 'old-access');
    await storage.write(key: 'wrf_refresh_token', value: 'old-refresh');
    await storage.write(key: 'wrf_jwt_expires_at', value: '$expires');
    await storage.write(key: 'wrf_auth_wallet_scheme', value: 'ed25519');

    AppNetwork.activate('mainnet');
    expect(await keys.hasAuthSession(), isFalse);
    AppNetwork.activate('testnet');
    expect(await keys.getAuthToken(), 'old-access');
    expect(await keys.getRefreshToken(), 'old-refresh');
    expect(await keys.getAuthWalletScheme(), 'ed25519');
  });

  for (final active in ['testnet', 'mainnet']) {
    test('a new wallet saved on $active ends both sessions', () async {
      await signIn('testnet');
      AppNetwork.activate('mainnet');
      await signIn('mainnet');
      AppNetwork.activate(active);
      await keys.storeKeys(
        mnemonic: 'new words',
        privateKey: 'new-key',
        address: '0x2222222222222222222222222222222222222222',
      );
      for (final network in ['testnet', 'mainnet']) {
        AppNetwork.activate(network);
        expect(await keys.hasAuthSession(), isFalse, reason: network);
        expect(await keys.getAuthWalletScheme(), isNull, reason: network);
      }
    });
  }

  test('a wallet that could not be saved keeps both sessions', () async {
    final failing = _FailsOnce(storage, 'wrf_private_key');
    keys = KeyManager(
      biometric: BiometricService(client: FakeLocalAuthClient()),
      storage: failing,
    );
    await signIn('testnet');
    AppNetwork.activate('mainnet');
    await signIn('mainnet');
    failing.armed = true;
    await expectLater(
      keys.storeKeys(mnemonic: 'm', privateKey: 'p', address: _address),
      throwsA(isA<WalletSaveFailure>()),
    );
    expect(await keys.getAuthToken(), 'mainnet-access');
    AppNetwork.activate('testnet');
    expect(await keys.getAuthToken(), 'testnet-access');
  });
}

class _FailsOnce implements KeyValueStorage {
  _FailsOnce(this._inner, this._key);
  final KeyValueStorage _inner;
  final String _key;
  bool armed = false;

  @override
  Future<String?> read({required String key}) => _inner.read(key: key);

  @override
  Future<void> write({required String key, String? value}) {
    if (armed && key == _key) {
      armed = false;
      throw StateError('write failed');
    }
    return _inner.write(key: key, value: value);
  }

  @override
  Future<void> deleteAll() => _inner.deleteAll();
}
