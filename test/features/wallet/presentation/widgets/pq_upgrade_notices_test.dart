import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wrfcoin_mobile/features/wallet/domain/pq_upgrade_notice.dart';
import 'package:wrfcoin_mobile/features/wallet/presentation/widgets/pq_upgrade_notices.dart';

import '../../../../test_helpers/screenshot_fonts.dart';

Future<void> _pump(
  WidgetTester tester, {
  required bool? ownsStation,
  required VoidCallback onUpgrade,
  ThemeData? theme,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: theme,
      home: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: PqUpgradeNotices(
            ownsStation: ownsStation,
            onUpgrade: onUpgrade,
          ),
        ),
      ),
    ),
  );
}

Future<void> _tick(WidgetTester tester, Key key) async {
  await tester.ensureVisible(find.byKey(key));
  await tester.tap(find.byKey(key));
  await tester.pump();
}

bool _buttonEnabled(WidgetTester tester) => tester
    .widget<FilledButton>(find.byKey(PqUpgradeNotices.upgradeButtonKey))
    .enabled;

void main() {
  testWidgets('shows the send-allowlist notice and needs its tick', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var upgrades = 0;
    await _pump(tester, ownsStation: false, onUpgrade: () => upgrades++);

    expect(find.text(pqUpgradeAllowlistTitle), findsOneWidget);
    expect(find.text(pqUpgradeAllowlistNotice), findsOneWidget);
    expect(find.text(pqUpgradeAllowlistConfirmLabel), findsOneWidget);

    // Every other tick given: still disabled without the allowlist tick.
    await _tick(tester, PqUpgradeNotices.nodeBondTickKey);
    expect(_buttonEnabled(tester), isFalse);
    await tester.tap(find.byKey(PqUpgradeNotices.upgradeButtonKey));
    expect(upgrades, 0);

    await _tick(tester, PqUpgradeNotices.allowlistTickKey);
    expect(_buttonEnabled(tester), isTrue);
    await tester.tap(find.byKey(PqUpgradeNotices.upgradeButtonKey));
    expect(upgrades, 1);
  });

  testWidgets('shows the node-bond notice and needs its tick', (tester) async {
    tester.view.physicalSize = const Size(390, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var upgrades = 0;
    await _pump(tester, ownsStation: false, onUpgrade: () => upgrades++);

    expect(find.text(pqUpgradeNodeBondTitle), findsOneWidget);
    expect(find.text(pqUpgradeNodeBondNotice), findsOneWidget);
    expect(find.text(pqUpgradeNodeBondConfirmLabel), findsOneWidget);

    // Every other tick given: still disabled without the node-bond tick.
    await _tick(tester, PqUpgradeNotices.allowlistTickKey);
    expect(_buttonEnabled(tester), isFalse);
    await tester.tap(find.byKey(PqUpgradeNotices.upgradeButtonKey));
    expect(upgrades, 0);

    await _tick(tester, PqUpgradeNotices.nodeBondTickKey);
    expect(_buttonEnabled(tester), isTrue);
    await tester.tap(find.byKey(PqUpgradeNotices.upgradeButtonKey));
    expect(upgrades, 1);
  });

  for (final (owns, text) in [
    (true, pqUpgradeStationOwnerNotice),
    (null, pqUpgradeStationUnknownNotice),
  ]) {
    testWidgets('owns a station: $owns: the upgrade waits, with no way to '
        'tick past it', (tester) async {
      tester.view.physicalSize = const Size(390, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await _pump(tester, ownsStation: owns, onUpgrade: () {});
      expect(find.text(text), findsOneWidget);
      expect(find.byType(CheckboxListTile), findsNothing);
      expect(find.byKey(PqUpgradeNotices.upgradeButtonKey), findsNothing);
    });
  }

  testWidgets('says both signatures come from one phrase and it is final', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await _pump(tester, ownsStation: false, onUpgrade: () {});
    expect(find.textContaining('one recovery phrase'), findsOneWidget);
    expect(find.textContaining('not a second way to recover'), findsOneWidget);
    expect(find.textContaining('cannot be undone'), findsOneWidget);
    expect(
      find.textContaining(RegExp('quantum.?(proof|safe)|unbreakable', caseSensitive: false)),
      findsNothing,
    );
  });

  testWidgets('an account with no station sees the plain station notice', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await _pump(tester, ownsStation: false, onUpgrade: () {});
    expect(find.text(pqUpgradeStationNotice), findsOneWidget);
    expect(find.byType(CheckboxListTile), findsNWidgets(2));
  });

  // PR screenshots, rendered only with SCREENSHOT_FONT_DIR set. See
  // test_helpers/screenshot_fonts.dart.
  for (final (name, size) in screenshotSizes) {
    for (final (mode, brightness) in [
      ('light', Brightness.light),
      ('dark', Brightness.dark),
    ]) {
      testWidgets('screenshot $name $mode', (tester) async {
        await loadScreenshotFonts();
        tester.view.physicalSize = Size(size.width, size.width < 600 ? 700 : 480);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await _pump(
          tester,
          ownsStation: false,
          onUpgrade: () {},
          theme: ThemeData(
            brightness: brightness,
            colorSchemeSeed: const Color(0xFF2E7D32),
          ),
        );
        await tester.pumpAndSettle();
        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile(
            '../../../../../docs/screens/pq_upgrade/notices-$mode-$name.png',
          ),
        );
      }, skip: Platform.environment['SCREENSHOT_FONT_DIR'] == null);
    }
  }
}
