import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wrfcoin_mobile/core/formatting/reported_amount.dart';
import 'package:wrfcoin_mobile/features/governance/data/repositories/governance_repository_impl.dart';
import 'package:wrfcoin_mobile/features/governance/presentation/widgets/treasury_card.dart';

const _largeBase = '9007199254740993';
const _largeDisplay = '90071992.54740993';

Map<String, Object?> _units(String field, String encoding) => {
  'denomination': 'WRF',
  'baseUnitDecimals': 8,
  'baseUnitsPerUnit': '100000000',
  'available': true,
  'fields': {field: encoding},
};

// Exact backend#1430 treasury contract, including misleading legacy balances.
const _unknownTreasury = {
  'denomination': null,
  'baseUnitDecimals': null,
  'baseUnitsPerUnit': null,
  'available': false,
  'reason': 'treasury_units_not_established',
  'fields': {
    'balance': 'unknown',
    'totalDeposits': 'unknown',
    'totalWithdrawals': 'unknown',
  },
};

void _expectUnavailable(String text, Object? amount) {
  expect(find.text(text), findsOneWidget);
  expect(find.textContaining('WRF'), findsNothing);
  expect(find.textContaining('credits'), findsNothing);
  if (amount is String) expect(find.text(amount), findsNothing);
}

Future<void> _pumpTreasury(
  WidgetTester tester,
  Map<String, Object?> treasury,
) async {
  final dio = Dio()
    ..interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          handler.resolve(
            Response(
              requestOptions: options,
              statusCode: 200,
              data: {'success': true, 'data': treasury},
            ),
          );
        },
      ),
    );
  addTearDown(() => dio.close(force: true));
  final result = await tester.runAsync(
    () => GovernanceRepository(dio).getTreasuryInfo(),
  );
  final info = result!.getOrElse((failure) => fail('$failure'));
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: TreasuryCard(
          balance: info['balance'] as String?,
          amountUnits: info['amountUnits'],
        ),
      ),
    ),
  );
  expect(tester.takeException(), isNull);
}

void main() {
  test('actual station earnings field metadata converts exactly', () {
    final units = {
      ..._units('totals.rewardedBaseUnits', 'base_units'),
      'fields': {
        'earnings[].amountBaseUnits': 'base_units',
        'earnings[].amountWrf': 'display_units',
        'totals.rewardedBaseUnits': 'base_units',
        'totals.rewardedWrf': 'display_units',
      },
    };
    expect(
      declaredWrfAmount(_largeBase, units, 'totals.rewardedBaseUnits'),
      '$_largeDisplay WRF',
    );
    expect(
      declaredWrfAmount(_largeDisplay, units, 'totals.rewardedWrf'),
      '$_largeDisplay WRF',
    );
    expect(declaredWrfAmount(_largeBase, units, 'earnings'), isNull);
    expect(
      declaredWrfAmount(_largeBase, {
        ...units,
        'available': false,
      }, 'totals.rewardedBaseUnits'),
      isNull,
    );
  });
  for (final value in [
    null,
    false,
    9007199254740992,
    1.5,
    '1e8',
    'NaN',
    '-1',
    '1.123456789',
  ]) {
    test('display_units refuses malformed or imprecise wire amount $value', () {
      expect(
        declaredWrfAmount(value, _units('balance', 'display_units'), 'balance'),
        isNull,
      );
    });
  }
  for (final amount in [_largeDisplay, '150000000.00000000', '0.00000000']) {
    testWidgets('backend unknown treasury hides legacy amount $amount', (
      tester,
    ) async {
      await _pumpTreasury(tester, {
        'balance': amount,
        'currency': 'WRF', // Legacy currency cannot override amountUnits.
        'amountUnits': _unknownTreasury,
      });
      _expectUnavailable('Balance unavailable', amount);
    });
    testWidgets('treasury absent metadata hides legacy amount $amount', (
      tester,
    ) async {
      await _pumpTreasury(tester, {'balance': amount, 'currency': 'WRF'});
      _expectUnavailable('Balance unavailable', amount);
    });
  }

  for (final (amount, encoding, expected) in [
    (_largeBase, 'base_units', _largeDisplay),
    (_largeDisplay, 'display_units', _largeDisplay),
    ('0', 'base_units', '0'),
  ]) {
    testWidgets('treasury $encoding $amount uses declared units exactly', (
      tester,
    ) async {
      await _pumpTreasury(tester, {
        'balance': amount,
        'amountUnits': _units('balance', encoding),
      });
      expect(find.text('$expected WRF'), findsOneWidget);
      expect(find.textContaining('Unit not reported'), findsNothing);
    });
  }

  for (final (name, override) in <(String, Map<String, Object?>)>[
    ('unavailable', {'available': false}),
    ('missing availability', {'available': null}),
    ('string availability', {'available': 'true'}),
    ('unknown denomination', {'denomination': null}),
    ('other denomination', {'denomination': 'OTHER'}),
    ('wrong decimals', {'baseUnitDecimals': 9}),
    ('string decimals', {'baseUnitDecimals': '8'}),
    ('missing decimals', {'baseUnitDecimals': null}),
    ('wrong ratio', {'baseUnitsPerUnit': '1000'}),
    ('missing ratio', {'baseUnitsPerUnit': null}),
    (
      'unknown encoding',
      {
        'fields': {'balance': 'unknown'},
      },
    ),
    (
      'wrong field',
      {
        'fields': {'totals.rewardedBaseUnits': 'base_units'},
      },
    ),
    ('missing fields', {'fields': null}),
  ]) {
    testWidgets('treasury $name refuses a WRF-looking number', (tester) async {
      await _pumpTreasury(tester, {
        'balance': _largeBase,
        'amountUnits': {..._units('balance', 'base_units'), ...override},
      });
      _expectUnavailable('Balance unavailable', _largeBase);
    });
  }

  for (final amount in [null, 'NaN', '150000000 WRF', '-1', false, 1.5]) {
    testWidgets('declared treasury cannot manufacture amount $amount', (
      tester,
    ) async {
      await _pumpTreasury(tester, {
        'balance': amount,
        'amountUnits': _units('balance', 'base_units'),
      });
      _expectUnavailable('Balance unavailable', amount);
    });
  }

  testWidgets('treasury card without metadata does not label caller strings', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: TreasuryCard(balance: _largeDisplay)),
      ),
    );
    _expectUnavailable('Balance unavailable', _largeDisplay);
  });
}
