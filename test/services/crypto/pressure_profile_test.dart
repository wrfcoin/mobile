import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wrfcoin_mobile/services/crypto/pressure_profile.dart';
import 'package:wrfcoin_mobile/services/crypto/commit_id.dart';

void main() {
  final vector = jsonDecode(
    File('test/fixtures/pressure-profile.json').readAsStringSync(),
  );
  final reveal = vector['reveal'];
  final commit = reveal['commit_id'] as String;
  final r = reveal['compute_receipt'];
  final worker = r['worker_id'] as String;
  final values = vector['result']['microPa'];
  Future<PressureWorkReceipt?> check({
    Map<String, dynamic> change = const {},
    String? pin,
    String? id,
    double pressure = 1013.25,
    List<dynamic>? samples,
  }) => PressureWorkReceipt.verify(
    response: {
      'submissionId': commit,
      'commitHash': commit,
      'computeReceipt': {...r as Map, ...change},
      'pressureProfile': {
        'heightsM': [100, 500, 1000],
        'pressurePa': 101325,
        'microPa': samples ?? values,
      },
    },
    commitId: id ?? commit,
    pressureHpa: pressure,
    workerPin: pin ?? worker,
  );

  test(
    'verifies the nine signed work tiers and pressure rounding controls',
    () async {
      final fixture = jsonDecode(
        File('test/fixtures/pressure-vectors.json').readAsStringSync(),
      );
      expect(fixture['vectors'], hasLength(9));
      for (final row in fixture['vectors']) {
        final job = row['job'];
        final r = row['reveal']['compute_receipt'];
        final receipt = await PressureWorkReceipt.verify(
          response: {
            'submissionId': job['commit'],
            'commitHash': job['commit'],
            'computeReceipt': r,
            'pressureProfile': {
              'heightsM': [100, 500, 1000],
              'pressurePa': job['pa'],
              'microPa': row['result']['microPa'],
            },
          },
          commitId: job['commit'],
          pressureHpa: (row['reveal']['data']['pressure_hpa'] as num)
              .toDouble(),
          workerPin: r['worker_id'],
        );
        expect(receipt?.workHash, row['result']['hash']);
      }
      for (final row in fixture['rounding']) {
        expect(
          (quantizeWeatherMeasurement((row[0] as num).toDouble()) * 100)
              .round(),
          row[1],
        );
      }
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'verifies worker vector and recalculates pressure independently',
    () async {
      final receipt = await check();
      expect(receipt?.workHash, vector['result']['hash']);
      expect(receipt?.commitId, commit);
      expect(receipt?.workFactor, 1000);
    },
  );
  test('rejects replay, missing pin, false result, mismatched inputs and malformed work', () async {
    for (final change in [
      {'signature': '0' * 128},
      {'work_factor': 0},
      {'work_factor': 1 << 30},
      {'task_id': 'other'},
      {'work_hash': 'f' * 64},
      {'nonce': 'a' * 64},
      {'completed_at': 0},
      {'extra': 1},
    ]) {
      expect(await check(change: change), isNull);
    }
    expect(await check(pin: ''), isNull);
    expect(await check(pin: 'a' * 64), isNull);
    expect(await check(id: 'f' * 64), isNull);
    expect(await check(pressure: 1000), isNull);
    expect(await check(samples: [1, 2, 3]), isNull);
  });
}
