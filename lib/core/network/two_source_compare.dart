/// Pure two-source snapshot verification utility, aligned with WRFCoin Desktop
/// (`src/network/account.ts`) and Web (`src/utils/twoSourceCompare.js`).
library;

class TwoSourceSnapshot {
  const TwoSourceSnapshot({
    required this.source,
    required this.chainId,
    required this.networkId,
    required this.tipHeight,
    required this.observedAtMs,
    this.genesisHash,
    this.finalizedHeight,
    this.value,
    this.nonce,
  });

  final String source;
  final String chainId;
  final String networkId;
  final String? genesisHash;
  final int tipHeight;
  final int? finalizedHeight;
  final String? value;
  final String? nonce;
  final int observedAtMs;
}

class TwoSourceResult {
  const TwoSourceResult.ok({
    required this.tipHeight,
    required this.finalizedHeight,
    required this.sources,
    required this.validUntilMs,
  }) : ok = true,
       reason = null;

  const TwoSourceResult.rejected(this.reason)
    : ok = false,
      tipHeight = null,
      finalizedHeight = null,
      sources = const [],
      validUntilMs = null;

  final bool ok;
  final String? reason;
  final int? tipHeight;
  final int? finalizedHeight;
  final List<String> sources;
  final int? validUntilMs;
}

const defaultSnapshotMaxAgeMs = 120000;

TwoSourceResult compareSnapshots(
  TwoSourceSnapshot a,
  TwoSourceSnapshot b, {
  required int nowMs,
  int maxAgeMs = defaultSnapshotMaxAgeMs,
}) {
  if (a.source.isEmpty || b.source.isEmpty || a.source == b.source) {
    return const TwoSourceResult.rejected('same_or_missing_source');
  }
  if (a.observedAtMs > nowMs ||
      b.observedAtMs > nowMs ||
      nowMs - a.observedAtMs > maxAgeMs ||
      nowMs - b.observedAtMs > maxAgeMs) {
    return const TwoSourceResult.rejected('stale_or_future_clock');
  }
  if (a.chainId != b.chainId || a.networkId != b.networkId) {
    return const TwoSourceResult.rejected('network_mismatch');
  }
  if (a.genesisHash != null && b.genesisHash != null) {
    String norm(String h) => h.toLowerCase().replaceFirst(RegExp('^0x'), '');
    if (norm(a.genesisHash!) != norm(b.genesisHash!)) {
      return const TwoSourceResult.rejected('genesis_mismatch');
    }
  }
  if (a.tipHeight != b.tipHeight) {
    return const TwoSourceResult.rejected('tip_mismatch');
  }
  if (a.finalizedHeight != b.finalizedHeight) {
    return const TwoSourceResult.rejected('finality_mismatch');
  }
  if (a.value != b.value) {
    return const TwoSourceResult.rejected('value_mismatch');
  }
  if (a.nonce != b.nonce) {
    return const TwoSourceResult.rejected('nonce_mismatch');
  }
  final oldest = a.observedAtMs < b.observedAtMs
      ? a.observedAtMs
      : b.observedAtMs;
  return TwoSourceResult.ok(
    tipHeight: a.tipHeight,
    finalizedHeight: a.finalizedHeight,
    sources: [a.source, b.source],
    validUntilMs: oldest + maxAgeMs,
  );
}
