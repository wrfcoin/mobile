import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';
import 'package:wrfcoin_mobile/features/wallet/data/models/tagged_key_status.dart';
import 'package:wrfcoin_mobile/features/wallet/data/models/wallet_model.dart';
import 'package:wrfcoin_mobile/features/wallet/data/repositories/wallet_repository_impl.dart';
import 'package:wrfcoin_mobile/features/collector/data/services/station_ownership_check.dart';
import 'package:wrfcoin_mobile/features/wallet/presentation/providers/pq_signing_provider.dart';
import 'package:wrfcoin_mobile/features/wallet/presentation/providers/wallet_provider.dart';
import 'package:wrfcoin_mobile/features/wallet/presentation/screens/post_quantum_wallet_screen.dart';
import 'package:wrfcoin_mobile/features/wallet/presentation/widgets/pq_upgrade_notices.dart';
import 'package:wrfcoin_mobile/services/api/api_client.dart';
import 'package:wrfcoin_mobile/services/auth/biometric_service.dart';
import 'package:wrfcoin_mobile/services/crypto/key_manager.dart';
import 'package:wrfcoin_mobile/services/crypto/pq_hybrid.dart';
import 'package:wrfcoin_mobile/services/crypto/wallet_setup_service.dart';

import '../../../../test_helpers/fakes.dart';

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

Future<void> _pumpScreen(
  WidgetTester tester,
  FakeWalletRepository repository, {
  bool? ownsStation,
  Future<bool?> Function()? stationCheck,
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

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        walletRepositoryProvider.overrideWithValue(repository),
        biometricServiceProvider.overrideWithValue(biometric),
        keyManagerProvider.overrideWithValue(
          KeyManager(biometric: biometric, storage: storage),
        ),
        walletProvider.overrideWith(
          () => _FixedWalletNotifier(derived.address),
        ),
        pqUpgradeOwnsStationProvider.overrideWith(
          (_) => stationCheck?.call() ?? Future.value(ownsStation),
        ),
      ],
      child: const MaterialApp(home: PostQuantumWalletScreen()),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'shows honest inactive notice before pq_hybrid_sig_v1 activates',
    (tester) async {
      final derived = await WalletSetupService().importFromMnemonic(_mnemonic);
      final repo = FakeWalletRepository(
        taggedKeyStatusResult: Right(
          TaggedKeyStatus(
            address: derived.address,
            nextHeight: 50000,
            featureActiveAtNextHeight: false,
            nextNonce: 0,
            generation: 0,
            upgraded: false,
            classicalDisabled: false,
          ),
        ),
      );

      await _pumpScreen(tester, repo, ownsStation: null);
      expect(find.byKey(const Key('pq-inactive-notice')), findsOneWidget);
      expect(find.byKey(PqUpgradeNotices.upgradeButtonKey), findsNothing);
      expect(repo.taggedKeyUpgradeCalls, 0);
    },
  );

  testWidgets(
    'active classical wallet requires all ticks, submits upgrade with acks=true, and zeroizes key',
    (tester) async {
      final derived = await WalletSetupService().importFromMnemonic(_mnemonic);
      final hash = List.filled(64, 'f').join();
      final repo = FakeWalletRepository(
        taggedKeyStatusResult: Right(
          TaggedKeyStatus(
            address: derived.address,
            nextHeight: 62205,
            featureActiveAtNextHeight: true,
            nextNonce: 0,
            generation: 0,
            upgraded: false,
            classicalDisabled: false,
          ),
        ),
        submitTaggedKeyUpgradeResult: Right({
          'hash': hash,
          'suite_tag': CryptoSuiteId.hybridEd25519MlDsa65,
          'status': 'submitted',
          'settled': false,
        }),
      );

      await _pumpScreen(tester, repo, ownsStation: false);
      final button = find.byKey(PqUpgradeNotices.upgradeButtonKey);
      expect(button, findsOneWidget);
      expect(tester.widget<FilledButton>(button).onPressed, isNull);

      await _tapVisible(tester, find.byKey(PqUpgradeNotices.allowlistTickKey));
      await _tapVisible(tester, find.byKey(PqUpgradeNotices.nodeBondTickKey));
      expect(tester.widget<FilledButton>(button).onPressed, isNotNull);

      // Two taps before the first biometric read completes must submit once.
      final upgrade = tester.widget<FilledButton>(button).onPressed!;
      upgrade();
      upgrade();
      await tester.pumpAndSettle();

      expect(repo.taggedKeyUpgradeCalls, 1);
      expect(button, findsNothing);
      expect(repo.lastUpgradeStationAck, isTrue);
      expect(repo.lastUpgradeAllowlistAck, isTrue);
      expect(repo.lastUpgradeNodeBondAck, isTrue);
      expect(find.byKey(const Key('pq-upgrade-receipt')), findsOneWidget);
      expect(find.text(hash), findsOneWidget);
      // Key material destroyed after upgrade submission.
      await expectLater(
        repo.lastHybridAccount!.signClassicalEd25519(
          Uint8List.fromList([9, 8, 7]),
        ),
        throwsStateError,
      );
    },
  );

  Future<FakeWalletRepository> upgradable() async {
    final derived = await WalletSetupService().importFromMnemonic(_mnemonic);
    return FakeWalletRepository(
      taggedKeyStatusResult: Right(
        TaggedKeyStatus(
          address: derived.address,
          nextHeight: 62205,
          featureActiveAtNextHeight: true,
          nextNonce: 0,
          generation: 0,
          upgraded: false,
          classicalDisabled: false,
        ),
      ),
    );
  }

  for (final (owns, title) in [
    (true, 'You own a station — please wait'),
    (null, 'We could not check for a station'),
  ]) {
    testWidgets('owns a station: $owns: no upgrade is offered', (tester) async {
      await _pumpScreen(tester, await upgradable(), ownsStation: owns);
      expect(find.text(title), findsOneWidget);
      expect(find.byKey(PqUpgradeNotices.upgradeButtonKey), findsNothing);
    });
  }

  testWidgets('an unknown owner can check again', (tester) async {
    bool? answer;
    await _pumpScreen(
      tester,
      await upgradable(),
      stationCheck: () async => answer,
    );
    expect(find.byKey(PqUpgradeNotices.upgradeButtonKey), findsNothing);
    answer = false;
    await _tapVisible(tester, find.text('Check again'));
    expect(find.byKey(PqUpgradeNotices.upgradeButtonKey), findsOneWidget);
  });

  testWidgets('a station found at the last moment stops the upgrade', (
    tester,
  ) async {
    bool? answer = false;
    final repo = await upgradable();
    await _pumpScreen(tester, repo, stationCheck: () async => answer);
    await _tapVisible(tester, find.byKey(PqUpgradeNotices.allowlistTickKey));
    await _tapVisible(tester, find.byKey(PqUpgradeNotices.nodeBondTickKey));
    answer = true;
    await _tapVisible(tester, find.byKey(PqUpgradeNotices.upgradeButtonKey));
    expect(repo.taggedKeyUpgradeCalls, 0);
    expect(find.text('You own a station — please wait'), findsOneWidget);
    expect(find.byKey(PqUpgradeNotices.upgradeButtonKey), findsNothing);
  });

  testWidgets('the ownership service failing at the last moment sends nothing', (
    tester,
  ) async {
    var available = true;
    final derived = await WalletSetupService().importFromMnemonic(_mnemonic);
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (o, h) {
            final mine = o.path.endsWith('/mine');
            final response = Response<dynamic>(
              requestOptions: o,
              statusCode: mine
                  ? 200
                  : o.path.endsWith('/ownership') && !available
                  ? 503
                  : 404,
              data: mine
                  ? {'success': true, 'stations': <Object>[], 'truncated': false}
                  : {
                      'error': {
                        'code': !o.path.endsWith('/ownership')
                            ? 'NOT_REGISTERED'
                            : available
                            ? 'STATION_NOT_REGISTERED'
                            : 'OWNERSHIP_STATE_UNAVAILABLE',
                      },
                    },
            );
            mine
                ? h.resolve(response)
                : h.reject(
                    DioException.badResponse(
                      statusCode: response.statusCode!,
                      requestOptions: o,
                      response: response,
                    ),
                  );
          },
        ),
      );
    final repo = await upgradable();
    await _pumpScreen(
      tester,
      repo,
      stationCheck: () =>
          StationOwnershipCheck(ApiClient(dio: dio)).ownsStation(
            derived.address,
          ),
    );
    await _tapVisible(tester, find.byKey(PqUpgradeNotices.allowlistTickKey));
    await _tapVisible(tester, find.byKey(PqUpgradeNotices.nodeBondTickKey));
    available = false;
    await _tapVisible(tester, find.byKey(PqUpgradeNotices.upgradeButtonKey));
    expect(repo.taggedKeyUpgradeCalls, 0);
    expect(find.text('We could not check for a station'), findsOneWidget);
    expect(find.byKey(PqUpgradeNotices.upgradeButtonKey), findsNothing);
  });

  testWidgets(
    'upgraded wallet shows active hybrid status and no upgrade button',
    (tester) async {
      final derived = await WalletSetupService().importFromMnemonic(_mnemonic);
      final repo = FakeWalletRepository(
        taggedKeyStatusResult: Right(
          TaggedKeyStatus(
            address: derived.address,
            nextHeight: 62250,
            featureActiveAtNextHeight: true,
            nextNonce: 1,
            generation: 1,
            upgraded: true,
            suiteTag: CryptoSuiteId.hybridEd25519MlDsa65,
            suiteName: 'HybridEd25519MlDsa65',
            keyId: '12' * 32,
            classicalDisabled: true,
          ),
        ),
      );

      await _pumpScreen(tester, repo, ownsStation: false);
      expect(find.byKey(const Key('pq-upgraded-notice')), findsOneWidget);
      expect(find.textContaining('Ed25519 + ML-DSA-65'), findsOneWidget);
      expect(find.textContaining('one recovery phrase'), findsOneWidget);
      expect(find.byKey(PqUpgradeNotices.upgradeButtonKey), findsNothing);
    },
  );
}
