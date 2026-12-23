import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wrfcoin_mobile/core/feature_flags/feature_flags.dart';
import 'package:wrfcoin_mobile/core/preferences/app_preferences.dart';
import 'package:wrfcoin_mobile/core/theme/app_theme.dart';
import 'package:wrfcoin_mobile/features/collector/presentation/screens/public_station_screen.dart';
import 'package:wrfcoin_mobile/features/collector/presentation/screens/pws_dashboard_screen.dart';
import 'package:wrfcoin_mobile/services/api/api_client.dart';

import '../../../test_helpers/fakes.dart';
import '../../../test_helpers/stub_http_adapter.dart';
import '../../../test_helpers/screenshot_fonts.dart';

// Everything here is made up. The shapes are the backend's anonymous answers:
// weather-routes.js GET /stations, station-detail-routes.ts /observations.
const _alias = 'st_0123456789ab';
const _owner = '0x1111111111111111111111111111111111111111';

const _listRead = 'GET /api/weather/stations';
const _stationRead = 'GET /api/stations/$_alias/observations';

Map<String, Object?> _row(
  String digit,
  String name,
  Object? status, [
  String? last,
]) => {
  'alias': 'st_${digit * 12}',
  'name': name,
  'latitude': 12.3,
  'longitude': -45.6,
  'status': status,
  'lastDataUpdate': last,
  'isActive': true,
  'qualityScore': 1,
};

Map<String, Object?> _list(List<Object?> rows, {bool more = false}) => {
  'stations': rows,
  'total': rows.length,
  'hasMore': more,
  'nextCursor': null,
  'source': 'wrfcoin-contributors',
};

final _four = _list([
  {
    ..._row('1', 'Sample garden', 'live', '2026-01-02T10:00:00.000Z'),
    'alias': _alias,
    // Never sent to the public; shown here to prove it would not be used.
    'ownerAddress': _owner,
  },
  _row('2', 'Sample harbour', 'stale', '2026-01-01T09:00:00.000Z'),
  _row('3', 'Sample hill', 'registered'),
  _row('4', 'Sample field', null),
]);

Map<String, Object?> _obs(Map<String, Object?> values) => {
  'timestamp': '2026-01-02T10:00:00.000Z',
  'temperatureC': null,
  'humidityPct': null,
  'pressureHpa': null,
  'windSpeedMs': null,
  'provenanceClass': 'real',
  ...values,
};

final _readings = {
  'observations': [
    _obs({
      'temperatureC': 12.34,
      'humidityPct': 101,
      'displayHumidityPct': 56,
      'pressureHpa': 1012.5,
    }),
    _obs({'timestamp': '2026-01-02T09:00:00.000Z', 'temperatureC': 0}),
    _obs({
      'timestamp': '2026-01-02T08:00:00.000Z',
      'temperatureC': 11,
      'provenanceClass': 'synthetic',
    }),
    _obs({'timestamp': '2026-01-02T07:00:00.000Z'}),
  ],
  'source': 'core4',
};

class _Flags extends FeatureFlagsNotifier {
  @override
  FeatureFlags build() => const FeatureFlags();
}

/// Method, and path with query, of every request.
late List<String> _asked;

/// The public edge's rules for the two reads, from infra
/// testnet/PUBLIC_ENDPOINTS.md. Any other query is a 404 there.
final _edge = [
  RegExp(r'^GET /api/weather/stations$'),
  RegExp(
    r'^GET /api/stations/[A-Za-z0-9_-]{1,64}/(observations|quality|submissions)(\?limit=1)?$',
  ),
];

/// What the edge answers for a read that is switched off.
const _off = (404, 'Not found');

Future<void> _show(
  WidgetTester tester,
  Widget screen, {
  (int, Object?) list = const (200, null),
  (int, Object?) readings = const (200, null),
}) async {
  _asked = [];
  final dio = stubDio(
    StubHttpAdapter((options) {
      final uri = options.uri;
      _asked.add(
        '${options.method} ${uri.path}${uri.hasQuery ? '?${uri.query}' : ''}',
      );
      if (options.path == '/weather/stations') return list;
      if (options.path == '/stations/$_alias/observations') return readings;
      return (404, {'error': 'not found'});
    }),
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appPreferencesStoreProvider.overrideWithValue(
          TestAppPreferencesStore(
            const AppPreferences(
              timezonePreference: TimezonePreference.utc,
              unitSystem: UnitSystem.metric,
            ),
          ),
        ),
        featureFlagsProvider.overrideWith(_Flags.new),
        apiClientProvider.overrideWithValue(ApiClient(dio: dio)),
      ],
      child: MaterialApp(theme: AppTheme.darkTheme, home: screen),
    ),
  );
  await tester.pumpAndSettle();
}

String _words(WidgetTester tester) => tester
    .widgetList<Text>(find.byType(Text))
    .map((text) => text.data ?? '')
    .join('\n');

void main() {
  setUp(() {
    final view = TestWidgetsFlutterBinding.ensureInitialized()
        .platformDispatcher
        .views
        .first;
    view
      ..physicalSize = const Size(390, 1800)
      ..devicePixelRatio = 1;
    addTearDown(view.reset);
  });

  group('the list', () {
    testWidgets('asks once, without a query, and tells the states apart', (
      tester,
    ) async {
      await _show(tester, const PwsDashboardScreen(), list: (200, _four));
      expect(_asked, [_listRead]);
      expect(find.textContaining('4 stations, 1 live.'), findsOneWidget);
      expect(find.textContaining(RegExp(r'^Live · last reading')), findsOne);
      expect(find.textContaining(RegExp(r'^Offline · last reading')), findsOne);
      expect(find.text('No readings yet'), findsOneWidget);
      expect(find.text('Status unknown'), findsOneWidget);
    });

    testWidgets('shows no position, owner, earnings or reading', (
      tester,
    ) async {
      await _show(tester, const PwsDashboardScreen(), list: (200, _four));
      expect(
        _words(tester),
        isNot(contains(RegExp(r'12\.3|45\.6|0x|earn|°|hPa|%'))),
      );
    });

    testWidgets('says when the server has more than it sent', (tester) async {
      await _show(
        tester,
        const PwsDashboardScreen(),
        list: (200, _list([_row('1', 'Sample garden', 'live')], more: true)),
      );
      expect(find.textContaining('The first 1 station, 1 live.'), findsOne);
    });

    testWidgets('an empty list is not a failed read', (tester) async {
      await _show(tester, const PwsDashboardScreen(), list: (200, _list([])));
      expect(find.text('No stations listed'), findsOneWidget);
      expect(find.text('Stations could not be read'), findsNothing);
    });

    for (final (name, answer) in [
      ('503', (503, {'error': 'x'})),
      ('an answer without a list', (200, {'success': true})),
      (
        'a row without a public alias',
        (
          200,
          _list([
            {'id': _owner, 'name': 'Sample'},
          ]),
        ),
      ),
    ]) {
      testWidgets('$name is a failed read, and Retry asks again', (
        tester,
      ) async {
        await _show(tester, const PwsDashboardScreen(), list: answer);
        expect(find.text('Stations could not be read'), findsOneWidget);
        expect(find.text('No stations listed'), findsNothing);
        expect(_words(tester), isNot(contains('0x')));
        await tester.tap(find.text('Retry'));
        await tester.pumpAndSettle();
        expect(_asked, [_listRead, _listRead]);
      });
    }

    testWidgets('switched off at the edge: not available, not empty', (
      tester,
    ) async {
      await _show(tester, const PwsDashboardScreen(), list: _off);
      expect(find.text('Stations not available'), findsOneWidget);
      expect(find.text('No stations listed'), findsNothing);
      expect(find.text('Stations could not be read'), findsNothing);
    });

    testWidgets('reads again when pulled, and never by itself', (tester) async {
      await _show(tester, const PwsDashboardScreen(), list: (200, _four));
      await tester.pump(const Duration(minutes: 30));
      expect(_asked, [_listRead]);
      await tester.fling(
        find.text('Sample garden'),
        const Offset(0, 500),
        1000,
      );
      await tester.pumpAndSettle();
      expect(_asked, [_listRead, _listRead]);
    });

    testWidgets('both reads are ones the public edge lets through', (
      tester,
    ) async {
      await _show(
        tester,
        const PwsDashboardScreen(),
        list: (200, _four),
        readings: (200, _readings),
      );
      await tester.tap(find.text('Sample garden'));
      await tester.pumpAndSettle();
      final reads = _asked.where((r) => !r.contains('/calibration-')).toList();
      expect(reads, [_listRead, _stationRead]);
      for (final (i, rule) in _edge.indexed) {
        expect(reads[i], matches(rule));
      }
    });

    testWidgets('a station opens by its alias', (tester) async {
      await _show(
        tester,
        const PwsDashboardScreen(),
        list: (200, _four),
        readings: (200, _readings),
      );
      await tester.tap(find.text('Sample garden'));
      await tester.pumpAndSettle();
      expect(find.text('Station $_alias'), findsOneWidget);
      expect(find.text('12.3°C'), findsOneWidget);
      expect(_asked, contains(_stationRead));
      expect(_asked.join(), isNot(contains(_owner)));
    });
  });

  group('a station', () {
    const page = PublicStationScreen(alias: _alias, name: 'Sample garden');

    testWidgets('shows a missing value as not reported and a real 0 as 0', (
      tester,
    ) async {
      await _show(tester, page, readings: (200, _readings));
      expect(find.text('56%'), findsOneWidget);
      expect(find.text('1012.5 hPa'), findsOneWidget);
      // Wind of the latest reading, and an earlier reading with no values.
      expect(find.text('Not reported'), findsNWidgets(2));
      expect(find.text('0.0°C'), findsOneWidget);
      expect(find.textContaining('test data'), findsOneWidget);
    });

    testWidgets('no recent readings is not a failed read', (tester) async {
      await _show(
        tester,
        page,
        readings: (200, {'observations': <Object>[], 'source': 'core4'}),
      );
      expect(find.text('No recent readings'), findsOneWidget);
      expect(find.text('Readings could not be read'), findsNothing);
    });

    for (final (name, answer) in [
      (
        'an empty answer marked unavailable',
        (
          200,
          {
            'observations': <Object>[],
            'source': 'backend-db',
            'unavailable': ['observations'],
          },
        ),
      ),
      ('503', (503, {'error': 'x'})),
      ('an answer without readings', (200, {'source': 'core4'})),
    ]) {
      testWidgets('$name is a failed read', (tester) async {
        await _show(tester, page, readings: answer);
        expect(find.text('Readings could not be read'), findsOneWidget);
        expect(find.text('No recent readings'), findsNothing);
        expect(find.text('Retry'), findsOneWidget);
      });
    }

    testWidgets('the backend knows no such station', (tester) async {
      await _show(
        tester,
        page,
        readings: (
          404,
          {
            'error': {
              'code': 'STATION_NOT_FOUND',
              'message': 'unknown station',
            },
          },
        ),
      );
      expect(find.text('Station not found'), findsOneWidget);
    });

    testWidgets('switched off at the edge is not "not found"', (tester) async {
      await _show(tester, page, readings: _off);
      expect(find.text('Readings not available'), findsOneWidget);
      expect(find.text('Station not found'), findsNothing);
    });

    testWidgets('reads again when pulled, and never by itself', (tester) async {
      int reads() => _asked.where((r) => r == _stationRead).length;
      await _show(tester, page, readings: (200, _readings));
      await tester.pump(const Duration(minutes: 30));
      expect(reads(), 1);
      await tester.fling(
        find.text('Latest reading'),
        const Offset(0, 500),
        1000,
      );
      await tester.pumpAndSettle();
      expect(reads(), 2);
    });

    testWidgets('a wallet address in the link is never sent', (tester) async {
      await _show(tester, const PublicStationScreen(alias: _owner));
      expect(find.text('Station not found'), findsOneWidget);
      expect(_asked, isEmpty);
    });
  });

  for (final (size, view) in [
    ('phone-390', const Size(390, 844)),
    ('desktop-1280', const Size(1280, 800)),
  ]) {
    for (final (name, screen, list, readings)
        in <(String, Widget, (int, Object?), (int, Object?))>[
          ('list', const PwsDashboardScreen(), (200, _four), (200, null)),
          (
            'list-empty',
            const PwsDashboardScreen(),
            (200, _list([])),
            (200, null),
          ),
          (
            'list-failed',
            const PwsDashboardScreen(),
            (503, {'error': 'x'}),
            (200, null),
          ),
          ('list-off', const PwsDashboardScreen(), _off, (200, null)),
          (
            'station',
            const PublicStationScreen(alias: _alias, name: 'Sample garden'),
            (200, null),
            (200, _readings),
          ),
          (
            'station-failed',
            const PublicStationScreen(alias: _alias, name: 'Sample garden'),
            (200, null),
            (503, {'error': 'x'}),
          ),
        ]) {
      testWidgets('$name $size', (tester) async {
        await loadScreenshotFonts();
        tester.view.physicalSize = view;
        await _show(tester, screen, list: list, readings: readings);
        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile(
            '../../../../docs/screens/weather_stations/$name-$size.png',
          ),
        );
      }, skip: Platform.environment['SCREENSHOT_FONT_DIR'] == null);
    }
  }
}
