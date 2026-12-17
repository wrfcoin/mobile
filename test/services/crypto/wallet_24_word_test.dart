import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bip39/bip39.dart' as bip39;
import 'package:flutter_test/flutter_test.dart';
import 'package:wrfcoin_mobile/core/network/app_network.dart';
import 'package:wrfcoin_mobile/services/crypto/pq_hybrid.dart';
import 'package:wrfcoin_mobile/services/crypto/wallet_setup_service.dart';
import 'package:wrfcoin_mobile/services/observability/telemetry_redactor.dart';

import '../../test_helpers/signing_networks.dart';

/// The words below are the public BIP-39 all-zero test phrase, never a wallet.
void main() {
  final vector =
      jsonDecode(
            File(
              'contract-fixtures/wallet-key-scheme-vector-24.json',
            ).readAsStringSync(),
          )
          as Map<String, dynamic>;
  final phrase = vector['mnemonic'] as String;
  final service = WalletSetupService();

  String hex(Iterable<int> bytes) =>
      bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  for (final network in ['testnet', 'mainnet']) {
    test('the shared 24-word vector, on $network', () async {
      AppNetwork.debugOverride(signingNetworks, saved: network);
      addTearDown(AppNetwork.debugReset);
      final wallet = await service.importFromMnemonic(phrase);
      final publicKey = await service.publicKeyFromEd25519Seed(
        wallet.privateKey,
      );
      expect(hex(publicKey), vector['ed25519_public_key_hex']);
      expect(wallet.address, vector['address']);
      expect(wallet.keyScheme, WalletSetupService.keyScheme);
    });
  }

  test('the post-quantum account of a 24-word wallet keeps its address', () async {
    final account = await HybridPqAccount.deriveFromMnemonic(phrase);
    addTearDown(account.destroy);
    expect(account.classicalAddress, vector['address']);
  });

  test('a new wallet has 24 words; 12 is a choice', () async {
    for (final (wallet, words, entropyBytes) in [
      (await service.generateWallet(), 24, 32),
      (await service.generateWallet(words: 24), 24, 32),
      (await service.generateWallet(words: 12), 12, 16),
    ]) {
      expect(wallet.mnemonic.split(' '), hasLength(words));
      expect(bip39.validateMnemonic(wallet.mnemonic), isTrue);
      expect(
        bip39.mnemonicToEntropy(wallet.mnemonic),
        hasLength(entropyBytes * 2),
      );
      final again = await service.importFromMnemonic(wallet.mnemonic);
      expect(again.address, wallet.address);
      expect(again.privateKey, wallet.privateKey);
    }
  });

  test('no other length can be generated', () {
    for (final words in [0, 11, 13, 15, 18, 21, 25]) {
      expect(() => service.generateWallet(words: words), throwsArgumentError);
    }
  });

  test('every byte value can occur in a new wallet\'s randomness', () {
    final seen = <int>{};
    for (var i = 0; i < 2000; i++) {
      final Uint8List bytes = WalletSetupService.secureRandomBytes(32);
      expect(bytes, hasLength(32));
      seen.addAll(bytes);
    }
    // 64,000 draws: each value is missing with a chance near 1 in 10^108.
    expect(seen, hasLength(256));
  });

  test('word checks work at both ends of 24 words', () {
    final words = phrase.split(' ');
    expect(
      service.verifyMnemonicSelections(
        mnemonic: phrase,
        indexes: const [0, 12, 23],
        responses: {0: words[0], 12: words[12], 23: ' Art '},
      ),
      isTrue,
    );
    expect(
      service.verifyMnemonicSelections(
        mnemonic: phrase,
        indexes: const [23],
        responses: const {23: 'abandon'},
      ),
      isFalse,
    );
    final picked = {
      for (var i = 0; i < 400; i++)
        ...service.pickVerificationIndexes(24, count: 3),
    };
    expect(picked, containsAll(<int>[0, 12, 23]));
  });

  test('a 24-word phrase never survives in a log line', () {
    final logged = TelemetryRedactor.redactMap({
      'message': 'failed: $phrase (saved)',
      'list': phrase.split(' '),
    }).toString();
    // Booleans, so a failure never prints the phrase.
    expect(logged.contains('abandon'), isFalse);
    expect(RegExp(r'\bart\b').hasMatch(logged), isFalse);
  });
}
