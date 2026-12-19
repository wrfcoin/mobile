// Same synthetic phone transport used for the native payment replay.
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wrfcoin_mobile/services/crypto/commit_id.dart';
import 'package:wrfcoin_mobile/services/crypto/pressure_profile.dart';
import 'package:wrfcoin_mobile/services/crypto/station_signing.dart';

List<int> decodeBytes(String hex) => [
  for (var i = 0; i < hex.length; i += 2)
    int.parse(hex.substring(i, i + 2), radix: 16),
];

void main() {
  test(
    'collector authorization and worker agree on one phone reading',
    () async {
      final fixture = jsonDecode(
        File('test/fixtures/observation-wire.json').readAsStringSync(),
      );
      final c = fixture['commit'];
      final r = fixture['reveal'];
      final work = r['compute_receipt'];
      final hpa = fixture['raw_hpa'] as double;
      final station = c['station_id'] as String;
      final local = computeCollectCommitId(
        pressureHpa: hpa,
        nonce: r['nonce'] as String,
        stationId: station,
        timestampSeconds: r['timestamp'] as int,
      );
      expect(c['commit_id'], local);
      expect(r['commit_id'], local);
      expect(jsonDecode(collectCanonicalPayload(hpa)), r['data']);
      final auth = Signature(
        decodeBytes(c['auth_signature'] as String),
        publicKey: SimplePublicKey(
          decodeBytes(c['auth_pubkey'] as String),
          type: KeyPairType.ed25519,
        ),
      );
      for (final network in ['111', '888']) {
        final message = commitAuthorizationMessage(
          chainId: network,
          networkId: network == '111' ? 'mainnet' : 'testnet',
          stationId: station,
          commitId: local,
          contributionType: 'contribution',
        );
        expect(
          await Ed25519().verify(message, signature: auth),
          network == '111',
        );
      }
      expect(work['worker_id'], isNot(c['auth_pubkey']));
      final verified = await PressureWorkReceipt.verify(
        response: {
          'submissionId': local,
          'commitHash': local,
          'computeReceipt': work,
          'pressureProfile': fixture['profile'],
        },
        commitId: local,
        pressureHpa: hpa,
        workerPin: work['worker_id'] as String,
      );
      expect(verified?.commitId, local);
      expect(verified?.workHash, work['work_hash']);
    },
  );
}
