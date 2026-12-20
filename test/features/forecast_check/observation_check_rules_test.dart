import 'package:flutter_test/flutter_test.dart';
import 'package:wrfcoin_mobile/features/forecast_check/domain/observation_check_rules.dart';

void main() {
  test('enforces cooldown and rate-limit backoff', () {
    expect(
      canCheckObservation(nowMs: 5000, lastAttemptMs: 0, cooldownMs: 10000),
      isFalse,
    );
    expect(
      canCheckObservation(nowMs: 10000, lastAttemptMs: 0, cooldownMs: 10000),
      isTrue,
    );
    expect(
      canCheckObservation(
        nowMs: 20000,
        lastAttemptMs: 0,
        cooldownMs: 10000,
        retryAfterMs: 30000,
      ),
      isFalse,
    );
    expect(
      canCheckObservation(nowMs: 100, lastAttemptMs: 200, cooldownMs: 0),
      isFalse,
    );
    expect(backoffDelayMs(0), 0);
    expect(backoffDelayMs(1), 60000);
    expect(backoffDelayMs(2), 120000);
    expect(backoffDelayMs(20), 3600000);
  });

  test('matches target windows and classifies gaps honestly', () {
    const target = 1766188800000;
    expect(matchesTargetWindow(targetMs: target, observedMs: target), isTrue);
    expect(
      matchesTargetWindow(targetMs: target, observedMs: target + 1800000),
      isTrue,
    );
    expect(
      matchesTargetWindow(targetMs: target, observedMs: target + 1800001),
      isFalse,
    );
    expect(
      classifyObservationCheck(
        targetMs: target,
        nowMs: target + 1000,
        hasScore: true,
      ),
      ObservationGapKind.scored,
    );
    expect(
      classifyObservationCheck(
        targetMs: target,
        nowMs: target + 1000,
        hasScore: false,
      ),
      ObservationGapKind.awaitingWindow,
    );
    expect(
      classifyObservationCheck(
        targetMs: target,
        nowMs: target + 1000,
        hasScore: false,
        unavailableReason: 'no_shared_variable',
      ),
      ObservationGapKind.noSharedVariable,
    );
    expect(
      classifyObservationCheck(
        targetMs: target,
        nowMs: target + 1000,
        hasScore: false,
        unavailableReason: 'no_chain_reading_in_target_hour',
      ),
      ObservationGapKind.observationMissing,
    );
    expect(
      classifyObservationCheck(
        targetMs: target,
        nowMs: target + 8 * 24 * 60 * 60 * 1000,
        hasScore: false,
      ),
      ObservationGapKind.observationMissing,
    );
  });
}
