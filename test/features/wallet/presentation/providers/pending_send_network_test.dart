import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wrfcoin_mobile/core/network/app_network.dart';
import 'package:wrfcoin_mobile/features/wallet/data/models/pending_send.dart';
import 'package:wrfcoin_mobile/features/wallet/data/repositories/wallet_repository_impl.dart';
import 'package:wrfcoin_mobile/features/wallet/presentation/providers/pending_send_provider.dart';
import 'package:wrfcoin_mobile/services/auth/biometric_service.dart';
import 'package:wrfcoin_mobile/services/crypto/key_manager.dart';
import 'package:wrfcoin_mobile/services/crypto/wallet_secure_storage.dart';

import '../../../../test_helpers/fakes.dart';
import '../../../../test_helpers/signing_networks.dart';

const _wallet = '0x1234567890abcdef1234567890abcdef12345678';
const _to = '0x2222222222222222222222222222222222222222';
final _now = DateTime.utc(2026, 12, 1, 12);

/// The wallet address is the same on both networks, so a saved send has to
/// remember which network it was made on.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const storage = WalletSecureStorage();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    AppNetwork.debugOverride(signingNetworks, saved: 'testnet');
  });
  tearDown(AppNetwork.debugReset);

  /// A fresh start of the app on the active network.
  Future<ProviderContainer> start() async {
    final keys = InMemoryKeyValueStorage();
    await keys.write(key: 'wrf_address', value: _wallet);
    final container = ProviderContainer(
      overrides: [
        walletRepositoryProvider.overrideWithValue(FakeWalletRepository()),
        walletSecureStorageProvider.overrideWithValue(storage),
        keyManagerProvider.overrideWithValue(
          KeyManager(
            biometric: BiometricService(client: FakeLocalAuthClient()),
            storage: keys,
          ),
        ),
        pendingSendClockProvider.overrideWithValue(() => _now),
      ],
    );
    await container.read(pendingSendProvider.notifier).ready;
    return container;
  }

  Future<void> send(ProviderContainer c, {required String nonce}) async {
    final notifier = c.read(pendingSendProvider.notifier);
    await notifier.begin(
      from: _wallet,
      to: _to,
      amountBaseUnits: '50000000',
      nonce: nonce,
    );
    await notifier.markSubmitted('a' * 64);
  }

  test('a testnet send neither shows nor blocks Send on mainnet', () async {
    final testnet = await start();
    await send(testnet, nonce: '7');
    expect(testnet.read(pendingSendProvider).blocksSend, isTrue);
    testnet.dispose();

    AppNetwork.activate('mainnet');
    final mainnet = await start();
    expect(mainnet.read(pendingSendProvider).send, isNull);
    expect(mainnet.read(pendingSendProvider).blocksSend, isFalse);

    // A mainnet send does not replace the testnet one either.
    await send(mainnet, nonce: '1');
    mainnet.dispose();
    AppNetwork.activate('testnet');
    final back = await start();
    addTearDown(back.dispose);
    expect(back.read(pendingSendProvider).send!.nonce, '7');
  });

  test('a send saved by an older version is a testnet send', () async {
    final saved = PendingSend(
      from: _wallet,
      to: _to,
      amountBaseUnits: '1',
      nonce: '3',
      submittedAt: _now,
      phase: PendingSendPhase.submitted,
    ).encode();
    FlutterSecureStorage.setMockInitialValues({'wrf_pending_send': saved});
    expect(await storage.getPendingSend(), saved);
    AppNetwork.activate('mainnet');
    expect(await storage.getPendingSend(), isNull);
  });

  test('clearing the wallet removes the saved send of both networks', () async {
    await storage.savePendingSend('testnet');
    AppNetwork.activate('mainnet');
    await storage.savePendingSend('mainnet');
    await storage.clearWalletData();
    expect(await const FlutterSecureStorage().readAll(), isEmpty);
  });
}
