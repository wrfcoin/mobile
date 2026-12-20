import 'package:flutter_test/flutter_test.dart';
import 'package:wrfcoin_mobile/features/network_nodes/domain/network_diagnosis.dart';

void main() {
  const nowMs = 1766232000000;
  NodeSnapshot base({
    int tip = 64000,
    int? finalized = 63999,
    num? blockAgeSeconds = 20,
    int? peers = 4,
    int observedAtMs = nowMs - 5000,
    bool? ready = true,
    String? syncState = 'complete',
    int? targetHeight = 64000,
    bool bftReadable = true,
    int? bftActivation,
    bool finalityPaused = false,
  }) => NodeSnapshot(
    tip: tip,
    finalized: finalized,
    blockAgeSeconds: blockAgeSeconds,
    peers: peers,
    observedAtMs: observedAtMs,
    ready: ready,
    syncState: syncState,
    targetHeight: targetHeight,
    bftReadable: bftReadable,
    bftActivation: bftActivation,
    finalityPaused: finalityPaused,
  );

  test('classifies healthy tracking and shared explainer rows', () {
    expect(diagnoseNode(base(), nowMs: nowMs).label, 'Tracking');
    expect(syncExplainerItems.length, greaterThanOrEqualTo(8));
    expect(
      syncExplainerItems.map((e) => e.label),
      contains('Finality scheduled'),
    );
  });

  test('distinguishes pre-activation zero BFT from missing metrics', () {
    expect(
      diagnoseNode(
        base(tip: 100, finalized: null, bftActivation: 500),
        nowMs: nowMs,
      ).label,
      'Finality scheduled',
    );
    expect(
      diagnoseNode(
        base(tip: 600, finalized: null, bftActivation: 500),
        nowMs: nowMs,
      ).label,
      'Awaiting finality',
    );
    expect(
      diagnoseNode(
        base(finalized: null, bftReadable: false),
        nowMs: nowMs,
      ).label,
      'Finality unknown',
    );
  });

  test('catches stale tip, clock mismatch, no peers, download, lag, pause', () {
    expect(
      diagnoseNode(base(blockAgeSeconds: 400), nowMs: nowMs).label,
      'Stale data',
    );
    expect(
      diagnoseNode(base(observedAtMs: nowMs + 10000), nowMs: nowMs).label,
      'Clock mismatch',
    );
    expect(diagnoseNode(base(peers: 0), nowMs: nowMs).label, 'No peers');
    expect(
      diagnoseNode(
        base(syncState: 'downloading', targetHeight: 65000),
        nowMs: nowMs,
      ).label,
      'Catching up',
    );
    expect(
      diagnoseNode(base(finalized: 63990), nowMs: nowMs).label,
      'Finality lag',
    );
    expect(
      diagnoseNode(base(finalityPaused: true), nowMs: nowMs).label,
      'Finality paused',
    );
    expect(
      diagnoseNode(
        base(tip: 100, finalized: 90, bftActivation: 200),
        nowMs: nowMs,
      ).label,
      'Inconsistent data',
    );
  });
}
