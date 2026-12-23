import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wrfcoin_mobile/core/theme/app_theme.dart';
import 'package:wrfcoin_mobile/features/collector/presentation/screens/station_profile_screen.dart';
import 'package:wrfcoin_mobile/features/collector/presentation/widgets/share_card.dart';
import 'package:wrfcoin_mobile/services/api/api_client.dart';

import '../../test_helpers/screenshot_fonts.dart';

/// Answers every request, whatever it asks for, with one status and body.
class _Server implements HttpClientAdapter {
  _Server(this.status, this.body);
  final int status;
  final Object body;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => ResponseBody.fromString(
    jsonEncode(body),
    status,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    },
  );
}

const _address = '0x1111111111111111111111111111111111111111';

/// The operator profile as the backend sends it.
Map<String, Object?> _profile([Map<String, Object?> over = const {}]) => {
  'success': true,
  'profile': {
    'walletAddress': '0x1111...1111',
    'displayName': 'Sample operator',
    'joinedAt': '2026-01-02T00:00:00.000Z',
    'totalSubmissions': 12,
    'qualityScore': 90,
    'rank': 3,
    'badges': ['First reading'],
    ...over,
  },
};

/// The answer for an address known only from its earnings: no weather numbers.
final _noStatistics = {
  'success': true,
  'profile': {
    'walletAddress': '0x1111...1111',
    'displayName': 'Operator-sample',
    'weatherStatisticsAvailable': false,
  },
};

Future<void> _show(WidgetTester tester, int status, Object body) async {
  final dio = Dio(BaseOptions(baseUrl: 'https://test.example/api'))
    ..httpClientAdapter = _Server(status, body);
  await tester.pumpWidget(
    ProviderScope(
      retry: (_, _) => null,
      overrides: [apiClientProvider.overrideWithValue(ApiClient(dio: dio))],
      child: MaterialApp(
        theme: AppTheme.darkTheme,
        home: const StationProfileScreen(stationId: _address),
      ),
    ),
  );
  expect(find.byType(CircularProgressIndicator), findsOneWidget);
  // Twice: the calibration card asks for its own data once the page is there.
  for (var i = 0; i < 2; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
  await tester.pump(const Duration(milliseconds: 100));
}

/// Every text on the page and on the share card, which is drawn off stage.
String _words(WidgetTester tester) => tester
    .widgetList<Text>(find.byType(Text, skipOffstage: false))
    .map((text) => text.data ?? '')
    .join('\n');

Finder _card(String text) => find.descendant(
  of: find.byType(ShareCard, skipOffstage: false),
  matching: find.text(text, skipOffstage: false),
  skipOffstage: false,
);

/// Things the page used to show although the server never sends them.
final _madeUp = RegExp(
  r'online|offline|uptime|Top \d+%|0\.0°|0 hPa|(?<![\d.])0%|coverage|data gap|forecasts\b|First reading|WRFCoin Station$',
  caseSensitive: false,
  multiLine: true,
);

void main() {
  setUp(() {
    final view = TestWidgetsFlutterBinding.ensureInitialized()
        .platformDispatcher
        .views
        .first;
    view
      ..physicalSize = const Size(390, 2400)
      ..devicePixelRatio = 1;
    addTearDown(view.reset);
  });

  testWidgets('shows what the server sent, on the page and the share card', (
    tester,
  ) async {
    await _show(tester, 200, _profile());
    expect(find.text('Sample operator'), findsOneWidget);
    expect(find.text('Jan 2026'), findsOneWidget);
    expect(find.text('90.0%'), findsOneWidget);
    expect(find.text('quality'), findsOneWidget);
    expect(find.text('12 readings sent'), findsOneWidget);
    expect(find.text('Rank #3'), findsOneWidget);
    for (final text in ['90.0%', 'Quality', '12', '#3', 'Rank by readings']) {
      expect(_card(text), findsOneWidget, reason: text);
    }
    expect(_words(tester), isNot(contains(_madeUp)));
  });

  testWidgets('no readings: says so, with no quality, rank or zeros', (
    tester,
  ) async {
    await _show(
      tester,
      200,
      _profile({'totalSubmissions': 0, 'qualityScore': 0, 'rank': null}),
    );
    expect(find.text('No readings yet'), findsOneWidget);
    expect(find.text('Readings unavailable'), findsNothing);
    expect(_card('None yet'), findsOneWidget);
    expect(
      _words(tester),
      isNot(contains(RegExp('quality|rank', caseSensitive: false))),
    );
    expect(_words(tester), isNot(contains(_madeUp)));
  });

  testWidgets('an answer without the numbers is not an empty station', (
    tester,
  ) async {
    await _show(tester, 200, _noStatistics);
    expect(find.text('Operator-sample'), findsOneWidget);
    expect(find.text('Readings unavailable'), findsOneWidget);
    expect(find.text('No readings yet'), findsNothing);
    expect(_card('Unavailable'), findsOneWidget);
    // The join date is not in the answer; today is not a stand-in for it.
    expect(find.text('Member since'), findsNothing);
    expect(_words(tester), isNot(contains(_madeUp)));
  });

  for (final (name, status, body, title) in [
    ('a failed read', 500, {'error': 'x'}, 'Failed to load station profile'),
    (
      'an answer that is no profile',
      200,
      {'success': true},
      'Failed to load station profile',
    ),
    (
      'no such station',
      404,
      {'error': 'Operator not found'},
      'No profile for this station yet',
    ),
  ]) {
    testWidgets('$name shows "$title" and no numbers', (tester) async {
      await _show(tester, status, body);
      expect(find.text(title), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
      expect(find.byType(ShareCard, skipOffstage: false), findsNothing);
      expect(find.text('No readings yet'), findsNothing);
    });
  }

  for (final (size, view) in [
    ('phone-390', const Size(390, 844)),
    ('desktop-1280', const Size(1280, 800)),
  ]) {
    for (final (state, status, body) in [
      ('readings', 200, _profile()),
      (
        'no-readings',
        200,
        _profile({'totalSubmissions': 0, 'qualityScore': 0, 'rank': null}),
      ),
      ('unavailable', 200, _noStatistics),
      ('failed', 500, {'error': 'x'}),
    ]) {
      testWidgets('$state $size', (tester) async {
        await loadScreenshotFonts();
        tester.view.physicalSize = view;
        await _show(tester, status, body);
        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile(
            '../../../docs/screens/station_profile/$state-$size.png',
          ),
        );
      }, skip: Platform.environment['SCREENSHOT_FONT_DIR'] == null);
    }
  }
}
