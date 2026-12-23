import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wrfcoin_mobile/core/theme/app_theme.dart';
import 'package:wrfcoin_mobile/features/collector/presentation/providers/station_archive_providers.dart';
import 'package:wrfcoin_mobile/features/collector/presentation/widgets/station_archive_card.dart';

import '../station_archive_fixtures.dart';

// Renders with SCREENSHOT_FONTS set to Flutter's bin/cache/artifacts/material_fonts:
// flutter test --update-goldens test/features/collector/presentation/station_archive_screenshots_test.dart
// The data is a synthetic fixture.
void main() {
  final fonts = Platform.environment['SCREENSHOT_FONTS'];

  const sizes = {'phone': Size(390, 1000), 'desktop': Size(1280, 800)};
  for (final MapEntry(key: name, value: size) in sizes.entries) {
    for (final light in [false, true]) {
      for (final stop in [false, true]) {
        final file =
            '${stop ? 'stop' : 'ask'}-$name${light ? '-light' : ''}.png';
        testWidgets(file, (tester) async {
          for (final (family, font) in const [
            ('Roboto', 'Roboto-Regular.ttf'),
            ('MaterialIcons', 'MaterialIcons-Regular.otf'),
          ]) {
            await (FontLoader(family)..addFont(
                  Future.value(
                    ByteData.sublistView(
                      File('$fonts/$font').readAsBytesSync(),
                    ),
                  ),
                ))
                .load();
          }
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final theme = light ? AppTheme.lightTheme : AppTheme.darkTheme;
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                stationArchiveWalletProvider.overrideWith(
                  (ref) async => archiveOwner,
                ),
                stationArchiveProvider(archiveOwner).overrideWith(
                  (ref) async => archiveView(stop ? runningYes() : null),
                ),
              ],
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: theme.copyWith(
                  textTheme: theme.textTheme.apply(fontFamily: 'Roboto'),
                ),
                home: Scaffold(
                  appBar: AppBar(title: const Text('Station security')),
                  body: ListView(
                    padding: const EdgeInsets.all(16),
                    children: const [StationArchiveCard()],
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          if (stop) {
            await tester.tap(find.text('Stop archiving new days'));
            await tester.pumpAndSettle();
          }
          await expectLater(
            find.byType(MaterialApp),
            matchesGoldenFile(
              '../../../../docs/screenshots/station-archive/$file',
            ),
          );
        }, skip: fonts == null);
      }
    }
  }
}
