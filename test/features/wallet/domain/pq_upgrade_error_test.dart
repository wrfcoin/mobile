import 'package:flutter_test/flutter_test.dart';
import 'package:wrfcoin_mobile/core/errors/failures.dart';
import 'package:wrfcoin_mobile/features/wallet/domain/pq_upgrade_notice.dart';
import 'package:wrfcoin_mobile/services/auth/biometric_service.dart';
import 'package:wrfcoin_mobile/services/crypto/key_manager.dart';

import '../../../test_helpers/fakes.dart';

void main() {
  test('maps owner-upgrade guard refusal codes to plain language', () {
    for (final code in [
      'TAGGED_KEY_UPGRADE_STATION_OWNER',
      'SP_STATION_OWNER_UPGRADE_REFUSED',
    ]) {
      final failure = mapPqUpgradeFailure(ServerFailure(code));
      expect(failure, isA<ValidationFailure>());
      expect(failure.message, pqUpgradeGuardOwnerError);
      expect(failure.message, isNot(contains(code)));
    }
    final recipient = mapPqUpgradeFailure(
      const ServerFailure('SP_STATION_UPGRADED_RECIPIENT'),
    );
    expect(recipient, isA<ValidationFailure>());
    expect(recipient.message, pqUpgradeGuardRecipientError);
    expect(recipient.message, isNot(contains('SP_STATION_UPGRADED_RECIPIENT')));
  });

  test('falls back safely for unrelated errors', () {
    const existing = ServerFailure('Network unreachable');
    expect(mapPqUpgradeFailure(existing), same(existing));
    expect(
      mapPqUpgradeFailure(StateError('unexpected')).message,
      'Unable to upgrade this wallet.',
    );
  });

  test('recognizes definite refusal codes only, never timeouts or 5xx', () {
    for (final code in definitePqUpgradeRefusalCodes) {
      expect(
        isDefinitePqUpgradeRefusal(ServerFailure(code, statusCode: 422)),
        isTrue,
      );
      expect(
        isDefinitePqUpgradeRefusal(ServerFailure(code, statusCode: 409)),
        isTrue,
      );
      expect(
        isDefinitePqUpgradeRefusal(ServerFailure(code, statusCode: 503)),
        isFalse,
      );
      expect(
        isDefinitePqUpgradeRefusal(ServerFailure(code, statusCode: 429)),
        isFalse,
      );
      expect(
        isDefinitePqUpgradeRefusal(NetworkFailure(code)),
        isFalse,
      );
    }
    expect(
      isDefinitePqUpgradeRefusal(const ServerFailure('timeout')),
      isFalse,
    );
    expect(
      isDefinitePqUpgradeRefusal(const ServerFailure('node busy', statusCode: 500)),
      isFalse,
    );
    expect(
      isDefinitePqUpgradeRefusal(StateError('lost reply')),
      isFalse,
    );
  });

  test('clearing fallback deny marker restores classical fallback after definite refusal', () async {
    final km = KeyManager(
      biometric: BiometricService(client: FakeLocalAuthClient()),
      storage: InMemoryKeyValueStorage(),
    );
    const addr = '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    await km.recordSigningMode(addr, classical: true);
    expect(await km.permitsClassicalFallback(addr), isTrue);

    await km.blockClassicalFallback(addr);
    expect(await km.permitsClassicalFallback(addr), isFalse);

    await km.clearClassicalFallbackBlockOnDefiniteRefusal(addr);
    expect(await km.permitsClassicalFallback(addr), isTrue);
  });
}
