import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wrfcoin_mobile/core/theme/app_theme.dart';
import 'package:wrfcoin_mobile/features/collector/presentation/providers/station_profile_provider.dart';
import 'package:wrfcoin_mobile/features/collector/presentation/screens/station_profile_screen.dart';
import 'package:wrfcoin_mobile/features/collector/presentation/widgets/share_card.dart';
import 'package:wrfcoin_mobile/services/api/api_client.dart';

import '../../test_helpers/screenshot_fonts.dart';

/// Answers every request with the operator profile the backend sends.
class _Profile implements HttpClientAdapter {
  _Profile(this.badges);
  final Object? badges;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => ResponseBody.fromString(
    jsonEncode({
      'success': true,
      'profile': {
        'displayName': 'Sample operator',
        'joinedAt': '2026-01-02T00:00:00.000Z',
        'totalSubmissions': 12,
        'qualityScore': 90,
        'rank': 3,
        'badges': badges,
      },
    }),
    200,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    },
  );
}

const _address = '0x1111111111111111111111111111111111111111';

ApiClient _client(Object? badges) => ApiClient(
  dio: Dio(BaseOptions(baseUrl: 'https://test.example/api'))
    ..httpClientAdapter = _Profile(badges),
);

void main() {
  for (final badges in [
    ['First reading', 'Seven days'],
    <String>[],
    null,
  ]) {
    testWidgets('badges $badges are never shown as the station model', (
      tester,
    ) async {
      final container = ProviderContainer(
        overrides: [apiClientProvider.overrideWithValue(_client(badges))],
      );
      addTearDown(container.dispose);
      final profile = (await tester.runAsync(
        () => container.read(stationProfileProvider(_address).future),
      ))!;

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            home: StationProfileScreen(stationId: _address),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Sample operator'), findsOneWidget);
      expect(find.text('First reading'), findsNothing);
      expect(find.text('WRFCoin Station'), findsNothing);

      await tester.pumpWidget(
        MaterialApp(
          home: SingleChildScrollView(
            child: ShareCard(profile: profile, repaintKey: GlobalKey()),
          ),
        ),
      );
      expect(find.text('Sample operator'), findsOneWidget);
      expect(find.text('First reading'), findsNothing);
      expect(find.text('WRFCoin Station'), findsNothing);
    });
  }

  for (final (name, size) in [
    ('phone-390', const Size(390, 844)),
    ('desktop-1280', const Size(1280, 800)),
  ]) {
    testWidgets('station profile $name', (tester) async {
      await loadScreenshotFonts();
      tester.view
        ..physicalSize = size
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final container = ProviderContainer(
        overrides: [
          apiClientProvider.overrideWithValue(_client(['First reading'])),
        ],
      );
      addTearDown(container.dispose);
      await tester.runAsync(
        () => container.read(stationProfileProvider(_address).future),
      );
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.darkTheme,
            home: const StationProfileScreen(stationId: _address),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile(
          '../../../docs/screens/station_profile/no-model-$name.png',
        ),
      );
    }, skip: Platform.environment['SCREENSHOT_FONT_DIR'] == null);
  }
}
