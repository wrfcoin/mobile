import 'dart:convert';
import 'dart:typed_data';

import 'package:bip39/bip39.dart' as bip39;
import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:pointycastle/digests/sha3.dart';
import 'package:purepq/purepq.dart';

import 'transparent_transfer_authorization.dart';

// Post-quantum hybrid wallet cryptography (Stage 2C-2) for WRFCoin mobile.
//
// Mirrors `wrfcoin/core4`:
// - `privacy/src/ml_dsa.rs` (`WRFCOIN_MLDSA_CONTEXT`, BIP-39 -> ML-DSA-65/87 seed derivation)
// - `shared-protocol/src/crypto/agility.rs` (`CryptoSuiteId`, `TaggedPublicKey`, `TaggedSignature`,
//   `KeyId`, `addr_v2`, `tagged_signing_preimage_v3`)
// - `shared-protocol/src/accounts/tagged_key.rs` (`TaggedKeyUpgradePayload`, `tagged_debit_message`,
//   `tagged_key_auth`)
//
// Pinned byte-for-byte against `contract-fixtures/pq-golden-vectors-v1.json`
// (`test/services/crypto/pq_hybrid_vector_test.dart`).

/// Wire suite tags matching `wrfcoin/core4` `CryptoSuiteId`.
abstract final class CryptoSuiteId {
  static const int ed25519 = 0x01;
  static const int hybridEd25519MlDsa65 = 0x10;
  static const int hybridEd25519MlDsa87 = 0x11;
}

/// Supported hybrid PQ wallet suites (`0x10` ML-DSA-65, `0x11` ML-DSA-87).
enum HybridPqSuite {
  hybridEd25519MlDsa65(CryptoSuiteId.hybridEd25519MlDsa65, MlDsa.mlDsa65),
  hybridEd25519MlDsa87(CryptoSuiteId.hybridEd25519MlDsa87, MlDsa.mlDsa87);

  const HybridPqSuite(this.tag, this.dsa);

  final int tag;
  final MlDsa dsa;
}

const String wrfcoinMlDsaContextString = 'wrfcoin.mldsa.v1';
const String taggedKeyAuthMember = 'tagged_key_auth';

final Uint8List wrfcoinMlDsaContext = Uint8List.fromList(
  utf8.encode(wrfcoinMlDsaContextString),
);
final Uint8List _mlDsa65SeedDomain = Uint8List.fromList(
  utf8.encode('wrfcoin.mldsa65.seed.v1'),
);
final Uint8List _mlDsa87SeedDomain = Uint8List.fromList(
  utf8.encode('wrfcoin.mldsa87.seed.v1'),
);
final Uint8List _keyIdDomain = Uint8List.fromList(
  utf8.encode('wrfcoin.key_id.v1'),
);
final Uint8List _addressV2Domain = Uint8List.fromList(
  utf8.encode('wrfcoin.addr.v2'),
);
final Uint8List _taggedSigPreimageV3Domain = Uint8List.fromList(
  utf8.encode('wrfcoin.sig.v3'),
);
final Uint8List _taggedKeyUpgradeAuthDomain = Uint8List.fromList(
  utf8.encode('wrfcoin.tagged_key_upgrade_auth.v1'),
);
final Uint8List _taggedKeyUpgradePopDomain = Uint8List.fromList(
  utf8.encode('wrfcoin.tagged_key_upgrade_pop.v1'),
);
final Uint8List _taggedKeyDebitDomain = Uint8List.fromList(
  utf8.encode('wrfcoin.tagged_key_debit.v1'),
);
final Uint8List _stakeAuthDomain = Uint8List.fromList(
  utf8.encode('wrfcoin_stake_auth_v2'),
);

const int ed25519PubkeyLen = 32;
const int ed25519SigLen = 64;
const int mlDsa65PubkeyLen = 1952;
const int mlDsa65SigLen = 3309;
const int mlDsa87PubkeyLen = 2592;
const int mlDsa87SigLen = 4627;

Uint8List _sha3256(Uint8List data) => SHA3Digest(256).process(data);

Uint8List _concat(List<List<int>> parts) {
  var total = 0;
  for (final part in parts) {
    total += part.length;
  }
  final out = Uint8List(total);
  var offset = 0;
  for (final part in parts) {
    out.setRange(offset, offset + part.length, part);
    offset += part.length;
  }
  return out;
}

Uint8List _u32le(int value) =>
    (ByteData(4)..setUint32(0, value, Endian.little)).buffer.asUint8List();

Uint8List _u64le(int value) {
  if (value < 0) {
    throw ArgumentError.value(value, 'value', 'must be unsigned');
  }
  return _u64leBigInt(BigInt.from(value));
}

Uint8List _u64leBigInt(BigInt value) {
  if (value < BigInt.zero || value > (BigInt.one << 64) - BigInt.one) {
    throw ArgumentError.value(value, 'value', 'must fit in uint64');
  }
  final out = Uint8List(8);
  var remaining = value;
  final mask = BigInt.from(0xff);
  for (var i = 0; i < 8; i++) {
    out[i] = (remaining & mask).toInt();
    remaining = remaining >> 8;
  }
  return out;
}

Uint8List _framed32(String text) {
  final bytes = utf8.encode(text);
  return _concat(<List<int>>[_u32le(bytes.length), bytes]);
}

Uint8List _framed64(List<int> bytes) =>
    _concat(<List<int>>[_u64le(bytes.length), bytes]);

/// Encodes [bytes] as lowercase hex without a `0x` prefix.
String pqBytesToHex(List<int> bytes) =>
    bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();

/// Decodes a hex string (with optional `0x` prefix) into raw bytes.
Uint8List pqHexToBytes(String hex) {
  final trimmed = hex.trim();
  final clean = trimmed.toLowerCase().startsWith('0x')
      ? trimmed.substring(2)
      : trimmed;
  if (!RegExp(r'^(?:[0-9a-fA-F]{2})*$').hasMatch(clean)) {
    throw ArgumentError('Invalid hex string');
  }
  return Uint8List.fromList(<int>[
    for (var i = 0; i < clean.length; i += 2)
      int.parse(clean.substring(i, i + 2), radix: 16),
  ]);
}

/// Formats a 20-byte account address as lowercase `0x...` hex.
String formatHexAddress20(Uint8List addressBytes) {
  if (addressBytes.length != 20) {
    throw ArgumentError(
      'Expected 20-byte address, got ${addressBytes.length}',
    );
  }
  return '0x${pqBytesToHex(addressBytes)}';
}

/// Parses a `0x`-prefixed or raw 20-byte hex address into bytes.
Uint8List parseAddress20(String addressHex) {
  final bytes = pqHexToBytes(addressHex);
  if (bytes.length != 20) {
    throw ArgumentError('Expected 20-byte address, got ${bytes.length}');
  }
  return bytes;
}

/// Derives the deterministic 32-byte ML-DSA-65 seed from a BIP-39 master seed.
Uint8List deriveMlDsa65SeedFromMaster(Uint8List masterSeed) => _sha3256(
  _concat(<List<int>>[
    _mlDsa65SeedDomain,
    _u64le(masterSeed.length),
    masterSeed,
  ]),
);

/// Derives the deterministic 32-byte ML-DSA-87 seed from a BIP-39 master seed.
Uint8List deriveMlDsa87SeedFromMaster(Uint8List masterSeed) => _sha3256(
  _concat(<List<int>>[
    _mlDsa87SeedDomain,
    _u64le(masterSeed.length),
    masterSeed,
  ]),
);

/// Computes `KeyId = SHA3-256("wrfcoin.key_id.v1" || taggedPublicKey)`.
Uint8List taggedKeyId(Uint8List taggedPublicKey) {
  if (taggedPublicKey.length < 2) {
    throw ArgumentError('Tagged public key is too short');
  }
  return _sha3256(_concat(<List<int>>[_keyIdDomain, taggedPublicKey]));
}

/// Computes `addr_v2 = SHA3-256("wrfcoin.addr.v2" || taggedPublicKey)[0..20]`.
Uint8List deriveAddressV2(Uint8List taggedPublicKey) {
  if (taggedPublicKey.length < 2) {
    throw ArgumentError('Tagged public key is too short');
  }
  return Uint8List.sublistView(
    _sha3256(_concat(<List<int>>[_addressV2Domain, taggedPublicKey])),
    0,
    20,
  );
}

/// Builds the domain-separated, genesis-bound v3 signing preimage matching
/// `core4` `tagged_signing_preimage_v3`.
Uint8List taggedSigningPreimageV3({
  required String chainId,
  required String networkId,
  required Uint8List genesisHash,
  required String domainTag,
  required int suite,
  required Uint8List canonicalBody,
}) {
  if (genesisHash.length != 32) {
    throw ArgumentError('genesisHash must be 32 bytes');
  }
  return _concat(<List<int>>[
    _taggedSigPreimageV3Domain,
    _framed32(chainId),
    _framed32(networkId),
    genesisHash,
    _framed32(domainTag),
    <int>[suite & 0xff],
    canonicalBody,
  ]);
}

/// Builds the current-key authorization message for `TransactionType::TaggedKeyUpgrade`.
Uint8List upgradeCurrentAuthMessage({
  required String chainId,
  required String networkId,
  required Uint8List account,
  required BigInt nonce,
  required int currentSuite,
  required Uint8List newTaggedPublicKey,
}) {
  if (account.length != 20) {
    throw ArgumentError('account must be 20 bytes');
  }
  return _concat(<List<int>>[
    _framed64(_taggedKeyUpgradeAuthDomain),
    _framed64(utf8.encode(chainId)),
    _framed64(utf8.encode(networkId)),
    _framed64(account),
    _framed64(_u64leBigInt(nonce)),
    _framed64(<int>[currentSuite & 0xff]),
    _framed64(newTaggedPublicKey),
  ]);
}

/// Builds the new-key proof-of-possession message for `TransactionType::TaggedKeyUpgrade`.
Uint8List upgradeNewPopMessage({
  required String chainId,
  required String networkId,
  required Uint8List account,
  required BigInt nonce,
  required Uint8List newTaggedPublicKey,
}) {
  if (account.length != 20) {
    throw ArgumentError('account must be 20 bytes');
  }
  if (newTaggedPublicKey.length < 2) {
    throw ArgumentError('newTaggedPublicKey is too short');
  }
  return _concat(<List<int>>[
    _framed64(_taggedKeyUpgradePopDomain),
    _framed64(utf8.encode(chainId)),
    _framed64(utf8.encode(networkId)),
    _framed64(account),
    _framed64(_u64leBigInt(nonce)),
    _framed64(<int>[newTaggedPublicKey[0]]),
    _framed64(newTaggedPublicKey),
  ]);
}

/// Wraps a canonical debit/stake authorization message for tagged PQ signing.
Uint8List taggedDebitMessage(HybridPqSuite suite, Uint8List innerMessage) =>
    _concat(<List<int>>[
      _taggedKeyDebitDomain,
      <int>[suite.tag],
      _u64le(innerMessage.length),
      innerMessage,
    ]);

/// Canonical bytes signed for a `Stake` / `Unstake` operation matching `core4`.
Uint8List stakeAuthorizationMessage({
  required String chainId,
  required String networkId,
  required String account,
  required BigInt amountBaseUnits,
  required bool isUnstake,
  required BigInt nonce,
}) => _concat(<List<int>>[
  _stakeAuthDomain,
  _framed32(chainId),
  _framed32(networkId),
  _framed32(account),
  _u64leBigInt(amountBaseUnits),
  <int>[isUnstake ? 1 : 0],
  _u64leBigInt(nonce),
]);

/// Holds an in-memory Ed25519 + ML-DSA-65/87 hybrid wallet account.
///
/// Call [destroy] when signing is complete to zeroize all secret material.
class HybridPqAccount {
  HybridPqAccount._({
    required this.suite,
    required Uint8List ed25519Seed,
    required this.ed25519PublicKey,
    required MlDsaKeyPair pqKeyPair,
    required this.taggedPublicKey,
    required this.keyId,
    required this.classicalAddress,
    required this.addrV2,
  }) : _ed25519Seed = ed25519Seed,
       _pqKeyPair = pqKeyPair;

  final HybridPqSuite suite;
  final Uint8List _ed25519Seed;
  final MlDsaKeyPair _pqKeyPair;

  final Uint8List ed25519PublicKey;
  final Uint8List taggedPublicKey;
  final Uint8List keyId;
  final String classicalAddress;
  final String addrV2;

  bool _destroyed = false;

  Uint8List get pqPublicKey => _pqKeyPair.publicKey;

  void _ensureAlive() {
    if (_destroyed) {
      throw StateError('Hybrid PQ signer was released');
    }
  }

  /// Derives a hybrid account directly from its 32-byte Ed25519 seed and
  /// 32-byte FIPS 204 ML-DSA seed.
  static Future<HybridPqAccount> deriveFromSeeds({
    required Uint8List ed25519Seed,
    required Uint8List pqSeed,
    HybridPqSuite suite = HybridPqSuite.hybridEd25519MlDsa65,
  }) async {
    if (ed25519Seed.length != 32) {
      throw ArgumentError('ed25519Seed must be 32 bytes');
    }
    if (pqSeed.length != 32) {
      throw ArgumentError('pqSeed must be 32 bytes');
    }

    final edSeedCopy = Uint8List.fromList(ed25519Seed);
    final edKeyPair = await Ed25519().newKeyPairFromSeed(edSeedCopy);
    final edPublicKey = Uint8List.fromList(
      (await edKeyPair.extractPublicKey()).bytes,
    );

    final pqSeedCopy = Uint8List.fromList(pqSeed);
    final pqKeyPair = suite.dsa.keyPairFromSeed(pqSeedCopy);
    pqSeedCopy.fillRange(0, pqSeedCopy.length, 0);

    final taggedPubkey = _concat(<List<int>>[
      <int>[suite.tag],
      edPublicKey,
      pqKeyPair.publicKey,
    ]);
    final keyId = taggedKeyId(taggedPubkey);
    final classicalAddr = formatHexAddress20(
      Uint8List.sublistView(_sha3256(edPublicKey), 0, 20),
    );
    final v2Addr = formatHexAddress20(deriveAddressV2(taggedPubkey));

    return HybridPqAccount._(
      suite: suite,
      ed25519Seed: edSeedCopy,
      ed25519PublicKey: edPublicKey,
      pqKeyPair: pqKeyPair,
      taggedPublicKey: taggedPubkey,
      keyId: keyId,
      classicalAddress: classicalAddr,
      addrV2: v2Addr,
    );
  }

  /// Derives a hybrid account deterministically from a BIP-39 mnemonic phrase.
  static Future<HybridPqAccount> deriveFromMnemonic(
    String mnemonic, {
    String passphrase = '',
    HybridPqSuite suite = HybridPqSuite.hybridEd25519MlDsa65,
  }) async {
    final normalized = mnemonic
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'\s+'), ' ');
    final bip39Seed = bip39.mnemonicToSeed(normalized, passphrase: passphrase);
    final slip10 = crypto.Hmac(
      crypto.sha512,
      utf8.encode('ed25519 seed'),
    ).convert(bip39Seed);
    final edSeed = Uint8List.fromList(slip10.bytes.sublist(0, 32));
    final pqSeed = suite == HybridPqSuite.hybridEd25519MlDsa87
        ? deriveMlDsa87SeedFromMaster(bip39Seed)
        : deriveMlDsa65SeedFromMaster(bip39Seed);

    try {
      return await deriveFromSeeds(
        ed25519Seed: edSeed,
        pqSeed: pqSeed,
        suite: suite,
      );
    } finally {
      bip39Seed.fillRange(0, bip39Seed.length, 0);
      edSeed.fillRange(0, edSeed.length, 0);
      pqSeed.fillRange(0, pqSeed.length, 0);
    }
  }

  /// Produces a classical 64-byte Ed25519 signature (used for current-key auth
  /// when upgrading a legacy Ed25519 account).
  Future<Uint8List> signClassicalEd25519(Uint8List message) async {
    _ensureAlive();
    final pair = await Ed25519().newKeyPairFromSeed(_ed25519Seed);
    final signature = await Ed25519().sign(message, keyPair: pair);
    return Uint8List.fromList(signature.bytes);
  }

  /// Produces a tagged hybrid signature: `[suite_tag] || ed25519_sig || mldsa_sig`.
  ///
  /// Uses hedged FIPS 204 signing by default (`deterministic = false`). Pass
  /// `deterministic: true` only for deterministic KAT/parity vectors.
  Future<Uint8List> signTagged(
    Uint8List message, {
    bool deterministic = false,
  }) async {
    _ensureAlive();
    final edSig = await signClassicalEd25519(message);
    final pqSig = suite.dsa.sign(
      _pqKeyPair.privateKey,
      message,
      context: wrfcoinMlDsaContext,
      deterministic: deterministic,
    );
    return _concat(<List<int>>[
      <int>[suite.tag],
      edSig,
      pqSig,
    ]);
  }

  /// Zeroizes all secret key material and disables further signing calls.
  void destroy() {
    _ed25519Seed.fillRange(0, _ed25519Seed.length, 0);
    _pqKeyPair.privateKey.fillRange(0, _pqKeyPair.privateKey.length, 0);
    final seed = _pqKeyPair.seed;
    if (seed != null) {
      seed.fillRange(0, seed.length, 0);
    }
    _destroyed = true;
  }
}

/// Strict dual-verify for hybrid Ed25519 + ML-DSA-65 (`0x10`) or ML-DSA-87 (`0x11`).
///
/// Both halves MUST verify; stripping or tampering either half returns `false`.
Future<bool> verifyHybridTaggedSignature({
  required Uint8List taggedPublicKey,
  required Uint8List message,
  required Uint8List taggedSignature,
}) async {
  if (taggedPublicKey.length < 2 || taggedSignature.length < 2) {
    return false;
  }
  final suite = taggedPublicKey[0];
  if (taggedSignature[0] != suite) {
    return false;
  }

  final MlDsa dsa;
  final int expectedPubLen;
  final int expectedSigLen;
  if (suite == CryptoSuiteId.hybridEd25519MlDsa65) {
    dsa = MlDsa.mlDsa65;
    expectedPubLen = 1 + ed25519PubkeyLen + mlDsa65PubkeyLen;
    expectedSigLen = 1 + ed25519SigLen + mlDsa65SigLen;
  } else if (suite == CryptoSuiteId.hybridEd25519MlDsa87) {
    dsa = MlDsa.mlDsa87;
    expectedPubLen = 1 + ed25519PubkeyLen + mlDsa87PubkeyLen;
    expectedSigLen = 1 + ed25519SigLen + mlDsa87SigLen;
  } else {
    return false;
  }

  if (taggedPublicKey.length != expectedPubLen ||
      taggedSignature.length != expectedSigLen) {
    return false;
  }

  final edPk = Uint8List.sublistView(taggedPublicKey, 1, 1 + ed25519PubkeyLen);
  final pqPk = Uint8List.sublistView(taggedPublicKey, 1 + ed25519PubkeyLen);
  final edSig = Uint8List.sublistView(taggedSignature, 1, 1 + ed25519SigLen);
  final pqSig = Uint8List.sublistView(taggedSignature, 1 + ed25519SigLen);

  final edOk = await Ed25519().verify(
    message,
    signature: Signature(
      edSig,
      publicKey: SimplePublicKey(edPk, type: KeyPairType.ed25519),
    ),
  );
  if (!edOk) {
    return false;
  }
  return dsa.verify(pqPk, message, pqSig, context: wrfcoinMlDsaContext);
}

/// Builds a dual-authorized `TransactionType::TaggedKeyUpgrade` payload upgrading
/// a classical Ed25519 account to [account]'s hybrid PQ key.
Future<Map<String, Object>> buildClassicalToHybridUpgradePayload({
  required String chainId,
  required String networkId,
  required String accountAddress,
  required BigInt nonce,
  required HybridPqAccount account,
  bool deterministic = false,
}) async {
  final accountBytes = parseAddress20(accountAddress);
  final authMsg = upgradeCurrentAuthMessage(
    chainId: chainId,
    networkId: networkId,
    account: accountBytes,
    nonce: nonce,
    currentSuite: CryptoSuiteId.ed25519,
    newTaggedPublicKey: account.taggedPublicKey,
  );
  final popMsg = upgradeNewPopMessage(
    chainId: chainId,
    networkId: networkId,
    account: accountBytes,
    nonce: nonce,
    newTaggedPublicKey: account.taggedPublicKey,
  );
  final currentAuthSig = await account.signClassicalEd25519(authMsg);
  final newPopSig = await account.signTagged(
    popMsg,
    deterministic: deterministic,
  );

  return <String, Object>{
    'account': accountAddress,
    'nonce': nonce.toInt(),
    'new_public_key': pqBytesToHex(account.taggedPublicKey),
    'current_auth_public_key': pqBytesToHex(account.ed25519PublicKey),
    'current_auth_signature': pqBytesToHex(currentAuthSig),
    'new_key_pop_signature': pqBytesToHex(newPopSig),
  };
}

/// Builds a hybrid PQ transparent transfer payload carrying `tagged_key_auth`.
Future<Map<String, Object>> buildHybridSignedTransfer({
  required String chainId,
  required String networkId,
  required String from,
  required String to,
  required int amountBaseUnits,
  required int nonce,
  required HybridPqAccount account,
  bool deterministic = false,
}) async {
  final inner = transparentTransferAuthorizationMessage(
    chainId: chainId,
    networkId: networkId,
    from: from,
    to: to,
    amountBaseUnits: amountBaseUnits,
    nonce: nonce,
  );
  final debitMsg = taggedDebitMessage(account.suite, inner);
  final sig = await account.signTagged(debitMsg, deterministic: deterministic);

  return <String, Object>{
    'from': from,
    'to': to,
    'amount': amountBaseUnits.toString(),
    'nonce': nonce.toString(),
    'transparent_opt_out': true,
    taggedKeyAuthMember: <String, String>{
      'public_key': pqBytesToHex(account.taggedPublicKey),
      'signature': pqBytesToHex(sig),
    },
  };
}

/// Builds a hybrid PQ `Stake` / `Unstake` payload carrying `tagged_key_auth`.
Future<Map<String, Object>> buildHybridSignedStake({
  required String chainId,
  required String networkId,
  required String accountAddress,
  required BigInt amountBaseUnits,
  required bool isUnstake,
  required BigInt nonce,
  required HybridPqAccount account,
  bool deterministic = false,
}) async {
  final inner = stakeAuthorizationMessage(
    chainId: chainId,
    networkId: networkId,
    account: accountAddress,
    amountBaseUnits: amountBaseUnits,
    isUnstake: isUnstake,
    nonce: nonce,
  );
  final debitMsg = taggedDebitMessage(account.suite, inner);
  final sig = await account.signTagged(debitMsg, deterministic: deterministic);

  return <String, Object>{
    'account': accountAddress,
    'amount': amountBaseUnits.toString(),
    'nonce': nonce.toString(),
    taggedKeyAuthMember: <String, String>{
      'public_key': pqBytesToHex(account.taggedPublicKey),
      'signature': pqBytesToHex(sig),
    },
  };
}
