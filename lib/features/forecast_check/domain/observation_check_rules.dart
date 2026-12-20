/// Pure observation-check window, cooldown, rate-limit backoff, and honest
/// gap rules, aligned with WRFCoin Desktop (`src/live/checks.ts`).
library;

enum ObservationGapKind { scored, awaitingWindow, observationMissing, noSharedVariable }

/// True when [nowMs] is after the cooldown (and any active rate-limit backoff).
bool canCheckObservation({
  required int nowMs,
  required int lastAttemptMs,
  required int cooldownMs,
  int retryAfterMs = 0,
}) {
  if (nowMs < lastAttemptMs) return false;
  final waitMs = retryAfterMs > cooldownMs ? retryAfterMs : cooldownMs;
  return nowMs - lastAttemptMs >= waitMs;
}

/// Bounded exponential backoff in milliseconds after consecutive 429/errors.
int backoffDelayMs(
  int consecutiveFailures, {
  int baseMs = 60000,
  int maxMs = 3600000,
}) {
  if (consecutiveFailures <= 0) return 0;
  final shift = consecutiveFailures - 1 > 6 ? 6 : consecutiveFailures - 1;
  final delay = baseMs * (1 << shift);
  return delay > maxMs ? maxMs : delay;
}

/// True when an observation timestamp matches the forecast target hour window.
bool matchesTargetWindow({
  required int targetMs,
  required int observedMs,
  int toleranceMs = 1800000,
}) => (observedMs - targetMs).abs() <= toleranceMs;

/// Classify a forecast receipt honestly without estimating missing truth.
ObservationGapKind classifyObservationCheck({
  required int targetMs,
  required int nowMs,
  required bool hasScore,
  String? unavailableReason,
  int gracePeriodMs = 7 * 24 * 60 * 60 * 1000,
}) {
  if (hasScore) return ObservationGapKind.scored;
  if (unavailableReason == 'no_shared_variable') {
    return ObservationGapKind.noSharedVariable;
  }
  if (unavailableReason == 'no_chain_reading_in_target_hour' ||
      nowMs > targetMs + gracePeriodMs) {
    return ObservationGapKind.observationMissing;
  }
  return ObservationGapKind.awaitingWindow;
}
