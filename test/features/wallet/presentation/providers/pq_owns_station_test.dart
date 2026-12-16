import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wrfcoin_mobile/features/wallet/presentation/providers/pq_signing_provider.dart';
import 'package:wrfcoin_mobile/services/api/api_client.dart';
import 'package:wrfcoin_mobile/services/auth/biometric_service.dart';
import 'package:wrfcoin_mobile/services/crypto/key_manager.dart';

import '../../../../test_helpers/fake_station_backend.dart';
import '../../../../test_helpers/fakes.dart';

typedef _Answer = (int status, Object? body);

const _notRegistered = (
  404,
  {
    'error': {'code': 'NOT_REGISTERED'},
  },
);
const _ledgerNotRegistered = (
  404,
  {
    'success': false,
    'error': {'code': 'STATION_NOT_REGISTERED'},
  },
);
const _noStations = (
  200,
  {'success': true, 'stations': <Object>[], 'truncated': false},
);

/// The upgrade cannot be undone, so "no station" needs every check to have
/// answered; anything less is unknown.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<ProviderContainer> start({
    required _Answer phone,
    required _Answer Function() mine,
    _Answer Function()? ledger,
  }) async {
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (o, h) {
            final (status, body) = switch (o.path) {
              '/weather/stations/mobile' => phone,
              '/weather/stations/mine' => mine(),
              final p when p.endsWith('/ownership') =>
                ledger?.call() ?? _ledgerNotRegistered,
              _ => (404, null),
            };
            if (status == 0) {
              return h.reject(
                DioException.receiveTimeout(
                  timeout: const Duration(seconds: 1),
                  requestOptions: o,
                ),
              );
            }
            final response = Response<dynamic>(
              requestOptions: o,
              statusCode: status,
              data: body,
            );
            status < 400
                ? h.resolve(response)
                : h.reject(
                    DioException.badResponse(
                      statusCode: status,
                      requestOptions: o,
                      response: response,
                    ),
                  );
          },
        ),
      );
    final keys = InMemoryKeyValueStorage();
    await keys.write(key: 'wrf_address', value: syntheticAddress);
    final container = ProviderContainer(
      overrides: [
        apiClientProvider.overrideWithValue(ApiClient(dio: dio)),
        keyManagerProvider.overrideWithValue(
          KeyManager(
            biometric: BiometricService(client: FakeLocalAuthClient()),
            storage: keys,
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    final sub = container.listen(pqUpgradeOwnsStationProvider, (_, _) {});
    addTearDown(sub.close);
    return container;
  }

  Future<bool?> check({
    required _Answer phone,
    required _Answer mine,
    _Answer ledger = _ledgerNotRegistered,
  }) async {
    final container = await start(
      phone: phone,
      mine: () => mine,
      ledger: () => ledger,
    );
    return container.read(pqUpgradeOwnsStationProvider.future);
  }

  test('a refresh asks the server again', () async {
    var mine = _noStations as _Answer;
    final container = await start(phone: _notRegistered, mine: () => mine);
    expect(
      await container.read(pqUpgradeOwnsStationProvider.future),
      isFalse,
    );
    mine = (503, null);
    expect(
      await container.refresh(pqUpgradeOwnsStationProvider.future),
      isNull,
    );
  });

  test('all three checks answered, no station: false', () async {
    expect(await check(phone: _notRegistered, mine: _noStations), isFalse);
  });

  for (final status in ['db_only', 'submitted', 'on_chain']) {
    test('a phone station ($status) counts as owning one', () async {
      expect(
        await check(
          phone: (200, {'stationId': syntheticStationId, 'status': status}),
          mine: _noStations,
        ),
        isTrue,
      );
    });
  }

  test('a home weather station counts as owning one', () async {
    expect(
      await check(
        phone: _notRegistered,
        mine: (
          200,
          {
            'success': true,
            'stations': [
              {'alias': 'a1', 'name': 'Roof'},
            ],
            'truncated': false,
          },
        ),
      ),
      isTrue,
    );
  });

  for (final (why, answer) in <(String, _Answer)>[
    ('list switched off', (404, null)),
    ('not signed in', (401, null)),
    ('server error', (503, null)),
    ('not the expected shape', (200, {'success': true})),
    ('reported as failed', (200, {'success': false, 'stations': <Object>[], 'truncated': false})),
    ('cut short', (200, {'success': true, 'stations': <Object>[], 'truncated': true})),
    ('does not say if cut short', (200, {'success': true, 'stations': <Object>[]})),
    (
      'not covering this wallet type yet',
      (200, {'success': true, 'stations': <Object>[], 'truncated': false, 'passkey': 'later'}),
    ),
  ]) {
    test('station list $why: unknown', () async {
      expect(await check(phone: _notRegistered, mine: answer), isNull);
    });
  }

  test('phone station status unreadable: unknown', () async {
    expect(await check(phone: (503, null), mine: _noStations), isNull);
  });

  for (final (why, answer) in <(String, _Answer)>[
    ('unavailable', (503, {'error': {'code': 'OWNERSHIP_STATE_UNAVAILABLE'}})),
    ('timed out', (0, null)),
    ('a generic 404', (404, null)),
    ('a station it cannot find', (404, {'error': {'code': 'STATION_NOT_FOUND'}})),
    ('a contract mismatch', (502, {'error': {'code': 'CORE4_CONTRACT_MISMATCH'}})),
    ('malformed', (200, {'isOwner': false})),
    ('not an object', (200, 'ok')),
    ('rate limited', (429, {'error': {'code': 'RATE_LIMITED'}})),
    ('naming another or no signed-in owner', (200, _ledger(isOwner: false))),
  ]) {
    test('ownership service $why: unknown', () async {
      expect(
        await check(phone: _notRegistered, mine: _noStations, ledger: answer),
        isNull,
      );
    });
  }

  test('the ownership service naming this account: true', () async {
    expect(
      await check(
        phone: _notRegistered,
        mine: _noStations,
        ledger: (200, _ledger(isOwner: true)),
      ),
      isTrue,
    );
  });
}

Map<String, Object?> _ledger({required bool isOwner}) => {
  'owner': syntheticAddress,
  'ownerCommitment': 'a' * 64,
  'isOwner': isOwner,
  'ownerNonce': 0,
  'frozen': null,
  'ownerDeactivated': false,
  'pendingRecovery': null,
  'rewardsSuspended': false,
  'features': {'stationOwnerConsent': true, 'stationOwnerActions': true},
  'observedAtHeight': 10,
  'settledHeight': 9,
};
