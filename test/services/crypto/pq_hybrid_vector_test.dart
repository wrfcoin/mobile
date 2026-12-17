import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:pointycastle/digests/sha3.dart';
import 'package:wrfcoin_mobile/services/crypto/pq_hybrid.dart';
import 'package:wrfcoin_mobile/services/crypto/transparent_transfer_authorization.dart';

Uint8List _u8(List<dynamic> arr) => Uint8List.fromList(arr.cast<int>());

List<int> _sha3(Uint8List bytes) => SHA3Digest(256).process(bytes).toList();

void main() {
  final fixtureFile = File('contract-fixtures/pq-golden-vectors-v1.json');
  final vectors =
      jsonDecode(fixtureFile.readAsStringSync()) as Map<String, dynamic>;
  final bip = vectors['bip39_derivation'] as Map<String, dynamic>;
  final masterSeed = _u8(bip['master_seed'] as List<dynamic>);
  final edSeed = _u8(bip['ed25519_seed'] as List<dynamic>);
  final genesisHash = _u8(vectors['genesis_hash'] as List<dynamic>);
  final chainId = vectors['chain_id'] as String;
  final networkId = vectors['network_id'] as String;

  test('pins the byte-identical core4 PQ golden vectors fixture', () {
    final bytes = fixtureFile.readAsBytesSync();
    expect(
      crypto.sha256.convert(bytes).toString(),
      '95f0de3de491bd92156fccfb452a5f3553bf08a12d6b99c39f70ce1ffe0bd107',
    );
  });

  test(
    'context string and BIP-39 -> ML-DSA-65/87 seed derivation match core4 byte-for-byte',
    () async {
      expect(wrfcoinMlDsaContextString, vectors['mldsa_context']);

      final s65 = deriveMlDsa65SeedFromMaster(masterSeed);
      final s87 = deriveMlDsa87SeedFromMaster(masterSeed);
      expect(s65.toList(), bip['mldsa65_seed']);
      expect(s87.toList(), bip['mldsa87_seed']);

      final acc65 = await HybridPqAccount.deriveFromSeeds(
        ed25519Seed: edSeed,
        pqSeed: s65,
        suite: HybridPqSuite.hybridEd25519MlDsa65,
      );
      expect(acc65.ed25519PublicKey.toList(), bip['ed25519_pubkey']);
      expect(
        acc65.classicalAddress,
        formatHexAddress20(_u8(bip['classical_address'] as List<dynamic>)),
      );
      expect(acc65.taggedPublicKey.length, bip['hybrid65_tagged_pubkey_len']);
      expect(_sha3(acc65.taggedPublicKey), bip['hybrid65_tagged_pubkey_sha3']);
      expect(taggedKeyId(acc65.taggedPublicKey).toList(), bip['hybrid65_key_id']);
      expect(
        deriveAddressV2(acc65.taggedPublicKey).toList(),
        bip['hybrid65_addr_v2'],
      );
      expect(
        acc65.addrV2,
        formatHexAddress20(_u8(bip['hybrid65_addr_v2'] as List<dynamic>)),
      );
      acc65.destroy();

      final acc87 = await HybridPqAccount.deriveFromSeeds(
        ed25519Seed: edSeed,
        pqSeed: s87,
        suite: HybridPqSuite.hybridEd25519MlDsa87,
      );
      expect(acc87.taggedPublicKey.length, bip['hybrid87_tagged_pubkey_len']);
      expect(_sha3(acc87.taggedPublicKey), bip['hybrid87_tagged_pubkey_sha3']);
      expect(taggedKeyId(acc87.taggedPublicKey).toList(), bip['hybrid87_key_id']);
      expect(
        deriveAddressV2(acc87.taggedPublicKey).toList(),
        bip['hybrid87_addr_v2'],
      );
      acc87.destroy();
    },
  );

  test(
    'deterministic HybridEd25519MlDsa65 (0x10) v3 signing matches core4 byte-for-byte and rejects tamper',
    () async {
      final v = vectors['hybrid65_v3_sign'] as Map<String, dynamic>;
      final preimage = taggedSigningPreimageV3(
        chainId: chainId,
        networkId: networkId,
        genesisHash: genesisHash,
        domainTag: v['domain'] as String,
        suite: v['suite_tag'] as int,
        canonicalBody: Uint8List.fromList(utf8.encode(v['body_utf8'] as String)),
      );
      expect(preimage.toList(), v['preimage_bytes']);
      expect(_u8(v['signing_rnd'] as List<dynamic>).every((b) => b == 0), isTrue);

      final acc = await HybridPqAccount.deriveFromSeeds(
        ed25519Seed: edSeed,
        pqSeed: _u8(bip['mldsa65_seed'] as List<dynamic>),
        suite: HybridPqSuite.hybridEd25519MlDsa65,
      );
      final sig = await acc.signTagged(preimage, deterministic: true);
      expect(sig.length, v['signature_len']);
      expect(_sha3(sig), v['signature_sha3']);
      expect(sig.sublist(0, 32).toList(), v['signature_prefix_32']);
      expect(sig.sublist(sig.length - 32).toList(), v['signature_suffix_32']);
      expect(
        await verifyHybridTaggedSignature(
          taggedPublicKey: acc.taggedPublicKey,
          message: preimage,
          taggedSignature: sig,
        ),
        isTrue,
      );

      // Flip 1 bit in Ed25519 half -> MUST fail.
      final badEd = Uint8List.fromList(sig);
      badEd[1 + 7] ^= 0x01;
      expect(
        await verifyHybridTaggedSignature(
          taggedPublicKey: acc.taggedPublicKey,
          message: preimage,
          taggedSignature: badEd,
        ),
        isFalse,
      );

      // Flip 1 bit in ML-DSA-65 half -> MUST fail.
      final badPq = Uint8List.fromList(sig);
      badPq[1 + 64 + 19] ^= 0x01;
      expect(
        await verifyHybridTaggedSignature(
          taggedPublicKey: acc.taggedPublicKey,
          message: preimage,
          taggedSignature: badPq,
        ),
        isFalse,
      );
      acc.destroy();
    },
  );

  test(
    'deterministic HybridEd25519MlDsa87 (0x11) v3 signing matches core4 byte-for-byte',
    () async {
      final v = vectors['hybrid87_v3_sign'] as Map<String, dynamic>;
      final preimage = taggedSigningPreimageV3(
        chainId: chainId,
        networkId: networkId,
        genesisHash: genesisHash,
        domainTag: v['domain'] as String,
        suite: v['suite_tag'] as int,
        canonicalBody: Uint8List.fromList(utf8.encode(v['body_utf8'] as String)),
      );
      expect(preimage.toList(), v['preimage_bytes']);
      expect(_u8(v['signing_rnd'] as List<dynamic>).every((b) => b == 0), isTrue);

      final acc = await HybridPqAccount.deriveFromSeeds(
        ed25519Seed: edSeed,
        pqSeed: _u8(bip['mldsa87_seed'] as List<dynamic>),
        suite: HybridPqSuite.hybridEd25519MlDsa87,
      );
      final sig = await acc.signTagged(preimage, deterministic: true);
      expect(sig.length, v['signature_len']);
      expect(_sha3(sig), v['signature_sha3']);
      expect(sig.sublist(0, 32).toList(), v['signature_prefix_32']);
      expect(sig.sublist(sig.length - 32).toList(), v['signature_suffix_32']);
      expect(
        await verifyHybridTaggedSignature(
          taggedPublicKey: acc.taggedPublicKey,
          message: preimage,
          taggedSignature: sig,
        ),
        isTrue,
      );
      acc.destroy();
    },
  );

  test(
    'TaggedKeyUpgradePayload preimages and dual signatures match core4 byte-for-byte',
    () async {
      final u = vectors['tagged_key_upgrade'] as Map<String, dynamic>;
      final accountBytes = _u8(u['account'] as List<dynamic>);
      final nonce = BigInt.from(u['nonce'] as int);
      final acc = await HybridPqAccount.deriveFromSeeds(
        ed25519Seed: edSeed,
        pqSeed: _u8(bip['mldsa65_seed'] as List<dynamic>),
        suite: HybridPqSuite.hybridEd25519MlDsa65,
      );

      final authMsg = upgradeCurrentAuthMessage(
        chainId: chainId,
        networkId: networkId,
        account: accountBytes,
        nonce: nonce,
        currentSuite: CryptoSuiteId.ed25519,
        newTaggedPublicKey: acc.taggedPublicKey,
      );
      final popMsg = upgradeNewPopMessage(
        chainId: chainId,
        networkId: networkId,
        account: accountBytes,
        nonce: nonce,
        newTaggedPublicKey: acc.taggedPublicKey,
      );
      expect(authMsg.toList(), u['current_auth_message_bytes']);
      expect(popMsg.toList(), u['new_pop_message_bytes']);

      final payload = await buildClassicalToHybridUpgradePayload(
        chainId: chainId,
        networkId: networkId,
        accountAddress: formatHexAddress20(accountBytes),
        nonce: nonce,
        account: acc,
        deterministic: true,
      );
      expect(
        pqHexToBytes(payload['current_auth_signature'] as String).toList(),
        u['current_auth_sig_bytes'],
      );
      expect(
        _sha3(pqHexToBytes(payload['new_key_pop_signature'] as String)),
        u['new_pop_sig_sha3'],
      );
      acc.destroy();
    },
  );

  test(
    'hybrid Transfer and Stake tagged_key_auth payloads match core4 byte-for-byte',
    () async {
      final d = vectors['hybrid_debit'] as Map<String, dynamic>;
      final fromHex = formatHexAddress20(_u8(d['from'] as List<dynamic>));
      final toHex = formatHexAddress20(_u8(d['to'] as List<dynamic>));
      final amount = d['amount'] as int;
      final nonce = d['nonce'] as int;

      final acc = await HybridPqAccount.deriveFromSeeds(
        ed25519Seed: edSeed,
        pqSeed: _u8(bip['mldsa65_seed'] as List<dynamic>),
        suite: HybridPqSuite.hybridEd25519MlDsa65,
      );

      final transferInner = transparentTransferAuthorizationMessage(
        chainId: chainId,
        networkId: networkId,
        from: fromHex,
        to: toHex,
        amountBaseUnits: amount,
        nonce: nonce,
      );
      final transferDebit = taggedDebitMessage(
        HybridPqSuite.hybridEd25519MlDsa65,
        transferInner,
      );
      expect(transferInner.toList(), d['transfer_inner_bytes']);
      expect(transferDebit.toList(), d['transfer_tagged_debit_bytes']);

      final signedTransfer = await buildHybridSignedTransfer(
        chainId: chainId,
        networkId: networkId,
        from: fromHex,
        to: toHex,
        amountBaseUnits: amount,
        nonce: nonce,
        account: acc,
        deterministic: true,
      );
      final transferAuth =
          signedTransfer[taggedKeyAuthMember] as Map<String, String>;
      expect(transferAuth['public_key'], pqBytesToHex(acc.taggedPublicKey));
      expect(
        _sha3(pqHexToBytes(transferAuth['signature']!)),
        d['transfer_hybrid_sig_sha3'],
      );

      final stakeInner = stakeAuthorizationMessage(
        chainId: chainId,
        networkId: networkId,
        account: fromHex,
        amountBaseUnits: BigInt.from(amount),
        isUnstake: false,
        nonce: BigInt.from(nonce),
      );
      final stakeDebit = taggedDebitMessage(
        HybridPqSuite.hybridEd25519MlDsa65,
        stakeInner,
      );
      expect(stakeInner.toList(), d['stake_inner_bytes']);
      expect(stakeDebit.toList(), d['stake_tagged_debit_bytes']);

      final signedStake = await buildHybridSignedStake(
        chainId: chainId,
        networkId: networkId,
        accountAddress: fromHex,
        amountBaseUnits: BigInt.from(amount),
        isUnstake: false,
        nonce: BigInt.from(nonce),
        account: acc,
        deterministic: true,
      );
      final stakeAuth = signedStake[taggedKeyAuthMember] as Map<String, String>;
      expect(
        _sha3(pqHexToBytes(stakeAuth['signature']!)),
        d['stake_hybrid_sig_sha3'],
      );
      acc.destroy();
    },
  );

  test(
    'deriveFromMnemonic produces deterministic keys and fails closed after destroy()',
    () async {
      const phrase =
          'abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about';
      final a = await HybridPqAccount.deriveFromMnemonic(phrase);
      final b = await HybridPqAccount.deriveFromMnemonic(phrase);
      expect(a.classicalAddress, b.classicalAddress);
      expect(a.addrV2, b.addrV2);
      expect(pqBytesToHex(a.taggedPublicKey), pqBytesToHex(b.taggedPublicKey));

      final msg = Uint8List.fromList(utf8.encode('mnemonic-hybrid-sign-check'));
      final sig = await a.signTagged(msg);
      expect(
        await verifyHybridTaggedSignature(
          taggedPublicKey: a.taggedPublicKey,
          message: msg,
          taggedSignature: sig,
        ),
        isTrue,
      );

      a.destroy();
      await expectLater(a.signTagged(msg), throwsStateError);
      await expectLater(a.signClassicalEd25519(msg), throwsStateError);
      b.destroy();
    },
  );
}
