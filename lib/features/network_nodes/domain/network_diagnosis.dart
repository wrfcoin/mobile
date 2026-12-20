/// Shared network diagnosis rules and sync-stage explainer, aligned with
/// WRFCoin Desktop (`src/sync.ts`, `src/operator.tsx`) and Web
/// (`src/utils/networkDiagnosis.js`) so all three apps use the same language
/// when inspecting chain 888 or chain 111.
library;

enum DiagnosisTone { ok, warn, bad, unknown }

class DiagnosisResult {
  const DiagnosisResult({
    required this.label,
    required this.tone,
    required this.hint,
  });

  final String label;
  final DiagnosisTone tone;
  final String hint;
}

class NodeSnapshot {
  const NodeSnapshot({
    required this.tip,
    this.finalized,
    this.blockAgeSeconds,
    this.peers,
    required this.observedAtMs,
    this.ready,
    this.syncState,
    this.targetHeight,
    this.bftReadable = true,
    this.bftActivation,
    this.finalityPaused = false,
  });

  final int tip;
  final int? finalized;
  final num? blockAgeSeconds;
  final int? peers;
  final int observedAtMs;
  final bool? ready;
  final String? syncState;
  final int? targetHeight;
  final bool bftReadable;
  final int? bftActivation;
  final bool finalityPaused;
}

class SyncExplainerItem {
  const SyncExplainerItem(this.label, this.detail);

  final String label;
  final String detail;
}

const syncExplainerItems = <SyncExplainerItem>[
  SyncExplainerItem(
    'Downloading blocks',
    'Catching up to a rolling peer download target. Remaining blocks can rise as peers announce newer blocks.',
  ),
  SyncExplainerItem(
    'Finality scheduled',
    'Before the scheduled BFT activation block, a zero BFT finalized height is normal and expected.',
  ),
  SyncExplainerItem(
    'Finality unknown',
    'No raw BFT height is available (for example, /metrics is unreadable). Fallback heights are never shown as finalized.',
  ),
  SyncExplainerItem(
    'Finality paused',
    'New blocks are arriving while BFT finality stands still. Treat newer blocks as unsettled until finality advances.',
  ),
  SyncExplainerItem(
    'Finality lag',
    'The tip is more than 3 blocks ahead of BFT finality. Watch later readings for the gap to close.',
  ),
  SyncExplainerItem(
    'Stale data',
    'Either the reading or the newest block is over 5 minutes old. Refresh before relying on heights.',
  ),
  SyncExplainerItem(
    'Clock mismatch',
    'The reading timestamp is ahead of your local clock. Check device time before trusting block ages.',
  ),
  SyncExplainerItem(
    'No peers',
    'The node reports zero connected peers. Check outbound connectivity and seed reachability.',
  ),
];

DiagnosisResult diagnoseNode(
  NodeSnapshot? sample, {
  required int nowMs,
  String error = '',
}) {
  if (error == 'Connecting to peers' || error == 'Waiting for genesis') {
    return DiagnosisResult(
      label: error,
      tone: DiagnosisTone.warn,
      hint: error == 'Connecting to peers'
          ? 'No connected peers reported yet. Check the seed address and outbound connectivity.'
          : 'Block one has not been verified yet. No height is accepted until genesis matches.',
    );
  }
  if (error.isNotEmpty) {
    return DiagnosisResult(
      label: error,
      tone: DiagnosisTone.bad,
      hint: error == 'Wrong network'
          ? 'Verify the expected chain ID and pinned genesis hash.'
          : 'Check API reachability and retry when available.',
    );
  }
  if (sample == null) {
    return const DiagnosisResult(
      label: 'Disconnected',
      tone: DiagnosisTone.unknown,
      hint: 'No snapshot has been read yet.',
    );
  }
  if (sample.finalized != null &&
      sample.bftActivation != null &&
      sample.bftActivation! > sample.tip) {
    return const DiagnosisResult(
      label: 'Inconsistent data',
      tone: DiagnosisTone.bad,
      hint: 'Finality signal conflicts with the local BFT activation schedule.',
    );
  }
  if (sample.syncState == 'stalled' ||
      sample.syncState == 'validation_halted') {
    return DiagnosisResult(
      label: 'Sync stopped',
      tone: DiagnosisTone.bad,
      hint: 'Downloader reports ${sample.syncState}. Check node logs before restarting.',
    );
  }
  if (sample.observedAtMs > nowMs) {
    return const DiagnosisResult(
      label: 'Clock mismatch',
      tone: DiagnosisTone.warn,
      hint: 'Check device time and refresh.',
    );
  }
  final readingAgeSec = (nowMs - sample.observedAtMs) / 1000.0;
  final blockAgeSec = sample.blockAgeSeconds == null
      ? null
      : sample.blockAgeSeconds! + readingAgeSec;
  if (readingAgeSec > 300 || (blockAgeSec != null && blockAgeSec > 300)) {
    return DiagnosisResult(
      label: 'Stale data',
      tone: DiagnosisTone.warn,
      hint: readingAgeSec > 300
          ? 'This snapshot is over five minutes old. Refresh before relying on these heights.'
          : 'The newest block is over five minutes old. Check peer sync and producer activity.',
    );
  }
  if (sample.peers == 0) {
    return const DiagnosisResult(
      label: 'No peers',
      tone: DiagnosisTone.warn,
      hint: 'Zero connected peers reported. Check outbound connectivity.',
    );
  }
  if ((sample.syncState == 'downloading' ||
          sample.syncState == 'discovering') &&
      sample.targetHeight != null &&
      sample.targetHeight! > sample.tip) {
    final remaining = sample.targetHeight! - sample.tip;
    return DiagnosisResult(
      label: 'Catching up',
      tone: DiagnosisTone.warn,
      hint: '$remaining ${remaining == 1 ? 'block' : 'blocks'} to the current download target.',
    );
  }
  if (sample.ready == false) {
    return const DiagnosisResult(
      label: 'Node not ready',
      tone: DiagnosisTone.warn,
      hint: 'The node readiness check has not passed yet.',
    );
  }
  if (sample.finalized == null &&
      sample.bftReadable &&
      sample.bftActivation != null) {
    if (sample.bftActivation! > sample.tip) {
      return DiagnosisResult(
        label: 'Finality scheduled',
        tone: DiagnosisTone.ok,
        hint: 'BFT activation is scheduled at block ${sample.bftActivation}. A zero reading is expected before then.',
      );
    }
    return const DiagnosisResult(
      label: 'Awaiting finality',
      tone: DiagnosisTone.warn,
      hint: 'The chain reached the scheduled activation height, but the raw BFT gauge is still zero.',
    );
  }
  if (sample.finalized == null) {
    return DiagnosisResult(
      label: 'Finality unknown',
      tone: DiagnosisTone.unknown,
      hint: sample.bftReadable
          ? 'The raw BFT height is zero. Wait for a finality signal before relying on new blocks.'
          : 'No raw BFT height is available. Check access to /metrics.',
    );
  }
  if (sample.finalityPaused) {
    return const DiagnosisResult(
      label: 'Finality paused',
      tone: DiagnosisTone.warn,
      hint: 'New blocks are arriving while BFT finality stands still. Treat newer blocks as unsettled.',
    );
  }
  if (sample.tip - sample.finalized! > 3) {
    final lag = sample.tip - sample.finalized!;
    return DiagnosisResult(
      label: 'Finality lag',
      tone: DiagnosisTone.warn,
      hint: 'BFT finality is $lag blocks behind the tip.',
    );
  }
  return const DiagnosisResult(
    label: 'Tracking',
    tone: DiagnosisTone.ok,
    hint: 'Tip and BFT finality are close.',
  );
}
