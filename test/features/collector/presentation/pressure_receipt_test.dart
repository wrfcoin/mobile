import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wrfcoin_mobile/core/network/app_network.dart';
import 'package:wrfcoin_mobile/features/collector/presentation/widgets/pressure_receipt_card.dart';
import 'package:wrfcoin_mobile/services/crypto/pressure_profile.dart';

import '../../../test_helpers/pressure_receipt.dart';
import '../../../test_helpers/screenshot_fonts.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late PressureWorkReceipt sample;
  setUpAll(() async {
    await loadFlutterCacheFonts();
    sample = await verifiedExample();
  });
  tearDown(AppNetwork.debugReset);

  Widget view(String id, {double scale = 1}) => MaterialApp(
    theme: ThemeData(useMaterial3: true, colorSchemeSeed: Colors.teal),
    home: MediaQuery(
      data: MediaQueryData(textScaler: TextScaler.linear(scale)),
      child: Scaffold(
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [PressureReceiptCard(receipt: sample, commitId: id)],
        ),
      ),
    ),
  );

  testWidgets('only the matching Mainnet result is shown', (t) async {
    AppNetwork.debugOverride(receiptNetworks, saved: 'testnet');
    await t.pumpWidget(view(sample.commitId));
    expect(find.text('Verified pressure profile'), findsNothing);
    AppNetwork.debugOverride(receiptNetworks, saved: 'mainnet');
    await t.pumpWidget(view('0' * 64));
    expect(find.text('Verified pressure profile'), findsNothing);
    await t.pumpWidget(view(sample.commitId));
    expect(find.text('Verified pressure profile'), findsOneWidget);
    expect(find.textContaining('1008.28'), findsOneWidget);
    expect(find.textContaining('1,000 m'), findsOneWidget);
    expect(find.textContaining('finalized payment'), findsOneWidget);
    expect(find.textContaining(sample.worker), findsNothing);
    expect(find.textContaining(sample.signature), findsNothing);
    expect(find.textContaining(sample.commitId), findsNothing);
    expect(find.textContaining('WRF earned'), findsNothing);
    expect(sample.microPa[2], lessThan(sample.microPa[0]));
    expect(() => sample.microPa[0] = 0, throwsUnsupportedError);
  });

  for (final (label, width, scale) in [
    ('narrow', 320.0, 1.8),
    ('phone', 390.0, 1.0),
    ('desktop', 1280.0, 1.0),
  ]) {
    testWidgets('verified card wraps at $label width', (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = Size(width, scale > 1 ? 1600 : 710);
      addTearDown(t.view.reset);
      AppNetwork.debugOverride(receiptNetworks, saved: 'mainnet');
      await t.pumpWidget(view(sample.commitId, scale: scale));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      final target = Platform.environment['PRESSURE_GOLDEN_DIR'];
      if (target != null && scale == 1) {
        await expectLater(
          find.byType(Scaffold),
          matchesGoldenFile(
            Uri.directory(target).resolve('receipt-$label.png'),
          ),
        );
      }
    });
  }
}
