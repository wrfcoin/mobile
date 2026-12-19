// Local verification of a worker result. A valid receipt is not chain inclusion.
import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:pointycastle/digests/sha3.dart';

import 'commit_id.dart';

const _task = 'pressure-profile-v1';
const _resolutions = {
  1000,
  2000,
  4000,
  24000,
  120000,
  480000,
  960000,
  2880000,
  14400000,
};
final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _hex128 = RegExp(r'^[0-9a-f]{128}$');
String _sha(List<int> bytes) =>
    SHA3Digest(256)
        .process(Uint8List.fromList(bytes))
        .map((n) => n.toRadixString(16).padLeft(2, '0'))
        .join();
List<int> _bytes(String h) => [
  for (int i = 0; i < h.length; i += 2)
    int.parse(h.substring(i, i + 2), radix: 16),
];

class PressureWorkReceipt {
  final String commitId;
  final String workHash;
  final int workFactor;
  final int completedAt;
  final String worker;
  final String signature;

  /// Local, recomputed pressure values. Offsets are 100, 500 and 1,000 m.
  final int pressurePa;
  final List<int> microPa;

  const PressureWorkReceipt._(
    this.commitId,
    this.workHash,
    this.workFactor,
    this.completedAt,
    this.worker,
    this.signature,
    this.pressurePa,
    this.microPa,
  );

  static Future<PressureWorkReceipt?> verify({
    required Map<String, dynamic> response,
    required String commitId,
    required double pressureHpa,
    String workerPin = const String.fromEnvironment(
      'WRFCOIN_PRESSURE_WORKER_PUBKEY',
    ),
  }) async {
    try {
      final r = response['computeReceipt'];
      final profile = response['pressureProfile'];
      if (r is! Map ||
          profile is! Map ||
          r.length != 7 ||
          response['commitHash'] != commitId ||
          response['submissionId'] != commitId ||
          !_hex64.hasMatch(commitId) ||
          !_hex64.hasMatch(workerPin) ||
          workerPin == ('0' * 64) ||
          r['task_id'] != _task ||
          r['worker_id'] != workerPin ||
          r['nonce'] != commitId ||
          !pressureHpa.isFinite ||
          pressureHpa <= 0) {
        return null;
      }
      final pa = (quantizeWeatherMeasurement(pressureHpa) * 100).round();
      final factor = r['work_factor'];
      final time = r['completed_at'];
      final hash = r['work_hash'];
      final sig = r['signature'];
      if (factor is! int ||
          !_resolutions.contains(factor) ||
          time is! int ||
          time <= 0 ||
          hash is! String ||
          !_hex64.hasMatch(hash) ||
          sig is! String ||
          !_hex128.hasMatch(sig) ||
          profile['pressurePa'] != pa ||
          pa < 30000 ||
          pa > 120000 ||
          !listEquals(profile['heightsM'] as List?, [100, 500, 1000])) {
        return null;
      }
      final signed = jsonEncode({
        'task_id': _task,
        'worker_id': workerPin,
        'work_hash': hash,
        'work_factor': factor,
        'completed_at': time,
        'nonce': commitId,
      });
      final digest = _sha(utf8.encode(signed));
      final message =
          'wrfcoin-sign-v1|wrfcoin.compute_receipt.v1|111|mainnet|$workerPin|$time|$commitId|$digest';
      final key = SimplePublicKey(_bytes(workerPin), type: KeyPairType.ed25519);
      if (!await Ed25519().verify(
        utf8.encode(message),
        signature: Signature(_bytes(sig), publicKey: key),
      )) {
        return null;
      }
      final result = await compute(_reproduce, (commitId, pa, factor));
      if (result.$1 != hash ||
          !listEquals(profile['microPa'] as List?, result.$2)) {
        return null;
      }
      return PressureWorkReceipt._(
        commitId,
        hash,
        factor,
        time,
        workerPin,
        sig,
        pa,
        List<int>.unmodifiable(result.$2),
      );
    } on Object {
      return null;
    }
  }
}

// The dimensionless dry-isothermal pressure ratio is rounded half-up after
// each midpoint step. BigInt keeps the same operations as u128 on the node.
(String, List<int>) _reproduce((String, int, int) job) {
  final (commit, pa, factor) = job;
  final m = factor ~/ 1000;
  final k = BigInt.from(2 * 28705 * 28815 * 10 * m);
  final a = k - BigInt.from(980665);
  final b = k + BigInt.from(980665);
  final half = b ~/ BigInt.two;
  final pressure = BigInt.from(pa);
  final halfScale = BigInt.from(500000000);
  final scale = BigInt.from(1000000000);
  var ratio = BigInt.from(1000000000000000);
  final bytes = ByteData(8016)
    ..setUint64(0, factor)
    ..setUint64(8, pa);
  final levels = <int>[];
  for (int z = 1; z <= 1000; z++) {
    for (int i = 0; i < m; i++) {
      ratio = (ratio * a + half) ~/ b;
    }
    final microPa = ((ratio * pressure + halfScale) ~/ scale).toInt();
    bytes.setUint64(8 + 8 * z, microPa);
    if (z == 100 || z == 500 || z == 1000) levels.add(microPa);
  }
  return (
    _sha([
      ...utf8.encode(_task),
      0,
      ..._bytes(commit),
      ...bytes.buffer.asUint8List(),
    ]),
    levels,
  );
}
