import 'package:flutter_test/flutter_test.dart';
import 'package:wrfcoin_mobile/core/network/two_source_compare.dart';

void main() {
  const nowMs = 1000000;
  TwoSourceSnapshot snap({
    String source = 'node-a',
    String chainId = '888',
    String networkId = 'testnet',
    String? genesisHash =
        '0x553a3758386d9631037d7469686acb4a121ced81dcf5cde256e2d05667c5f332',
    int tipHeight = 64000,
    int? finalizedHeight = 63999,
    String? value = '100',
    String? nonce = '1',
    int observedAtMs = nowMs - 10000,
  }) => TwoSourceSnapshot(
    source: source,
    chainId: chainId,
    networkId: networkId,
    genesisHash: genesisHash,
    tipHeight: tipHeight,
    finalizedHeight: finalizedHeight,
    value: value,
    nonce: nonce,
    observedAtMs: observedAtMs,
  );

  test('accepts two fresh independent agreeing snapshots', () {
    final result = compareSnapshots(snap(), snap(source: 'node-b'), nowMs: nowMs);
    expect(result.ok, isTrue);
    expect(result.sources, ['node-a', 'node-b']);
    expect(result.tipHeight, 64000);
  });

  test('rejects same source, stale, future clock, and disagreements', () {
    expect(
      compareSnapshots(snap(), snap(), nowMs: nowMs).reason,
      'same_or_missing_source',
    );
    expect(
      compareSnapshots(
        snap(observedAtMs: nowMs - 200000),
        snap(source: 'b'),
        nowMs: nowMs,
      ).reason,
      'stale_or_future_clock',
    );
    expect(
      compareSnapshots(
        snap(observedAtMs: nowMs + 1),
        snap(source: 'b'),
        nowMs: nowMs,
      ).reason,
      'stale_or_future_clock',
    );
    expect(
      compareSnapshots(snap(), snap(source: 'b', chainId: '111'), nowMs: nowMs)
          .reason,
      'network_mismatch',
    );
    expect(
      compareSnapshots(
        snap(),
        snap(source: 'b', genesisHash: '0x${'0' * 64}'),
        nowMs: nowMs,
      ).reason,
      'genesis_mismatch',
    );
    expect(
      compareSnapshots(
        snap(),
        snap(source: 'b', tipHeight: 64001),
        nowMs: nowMs,
      ).reason,
      'tip_mismatch',
    );
    expect(
      compareSnapshots(
        snap(),
        snap(source: 'b', finalizedHeight: 63998),
        nowMs: nowMs,
      ).reason,
      'finality_mismatch',
    );
    expect(
      compareSnapshots(snap(), snap(source: 'b', value: '101'), nowMs: nowMs)
          .reason,
      'value_mismatch',
    );
    expect(
      compareSnapshots(snap(), snap(source: 'b', nonce: '2'), nowMs: nowMs)
          .reason,
      'nonce_mismatch',
    );
  });
}
