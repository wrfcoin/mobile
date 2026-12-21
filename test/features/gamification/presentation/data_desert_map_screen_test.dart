import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_map/flutter_map.dart' show MarkerLayer;
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

import 'package:wrfcoin_mobile/core/theme/app_theme.dart';
import 'package:wrfcoin_mobile/features/gamification/presentation/screens/data_desert_map_screen.dart';
import 'package:wrfcoin_mobile/services/api/api_client.dart';
import 'package:wrfcoin_mobile/services/location/location_service.dart';

// ── Fakes ─────────────────────────────────────────────────────────────────────

class _FakeLocationService extends LocationService {
  final Position? _position;
  _FakeLocationService({this._position});

  @override
  Future<({double lat, double lng})?> getRoughCell() async {
    final position = _position;
    if (position == null) return null;
    return (
      lat: LocationService.anonymize(position.latitude),
      lng: LocationService.anonymize(position.longitude),
    );
  }

  @override
  Future<Position?> getCurrentPosition() async =>
      throw StateError('the map must not ask for a precise position');
}

Dio _mockDio(dynamic responseData) {
  final dio = Dio(BaseOptions(baseUrl: 'http://test.local'));
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) {
        handler.resolve(
          Response(requestOptions: options, statusCode: 200, data: responseData),
        );
      },
    ),
  );
  return dio;
}

// ── Helpers ────────────────────────────────────────────────────────────────────

const _kZones = [
  {'lat': 39.8, 'lng': -98.5, 'radius': 30.0, 'type': 'desert', 'rewardMultiplier': 2.0},
  {'lat': 36.1, 'lng': -115.1, 'radius': 25.0, 'type': 'sparse', 'rewardMultiplier': 1.5},
  {'lat': 47.6, 'lng': -122.3, 'radius': 20.0, 'type': 'covered', 'rewardMultiplier': 1.0},
];

Position _fakePosition({double lat = 37.77, double lng = -122.41}) => Position(
      latitude: lat,
      longitude: lng,
      timestamp: DateTime(2026, 4, 16),
      accuracy: 10,
      altitude: 0,
      altitudeAccuracy: 0,
      heading: 0,
      headingAccuracy: 0,
      speed: 0,
      speedAccuracy: 0,
    );

Widget _buildScreen({
  List<Map<String, dynamic>> zones = _kZones,
  Position? position,
}) {
  return ProviderScope(
    overrides: [
      apiClientProvider.overrideWithValue(ApiClient(dio: _mockDio({'zones': zones}))),
      locationServiceProvider.overrideWithValue(_FakeLocationService(position: position)),
    ],
    child: const MaterialApp(home: DataDesertMapScreen()),
  );
}

// ── Tests ──────────────────────────────────────────────────────────────────────

void main() {
  group('DataDesertMapScreen', () {
    testWidgets('renders app bar title', (tester) async {
      await tester.pumpWidget(_buildScreen());
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Data Desert Map'), findsOneWidget);
    });

    testWidgets('shows all three legend entries after zones load', (tester) async {
      await tester.pumpWidget(_buildScreen());
      await tester.pump(const Duration(milliseconds: 100));

      // Use parenthesis to match legend text only, not the AppBar "Data Desert Map" title
      expect(find.textContaining('Data Desert ('), findsOneWidget);
      expect(find.textContaining('Sparse ('), findsOneWidget);
      expect(find.textContaining('Covered ('), findsOneWidget);
    });

    testWidgets('legend shows reward multipliers from zone data', (tester) async {
      await tester.pumpWidget(_buildScreen());
      await tester.pump(const Duration(milliseconds: 100));

      // Multipliers from _kZones: desert=2×, sparse=1.5×, covered=1×
      expect(find.textContaining('2×'), findsWidgets);
      expect(find.textContaining('1.5×'), findsWidgets);
    });

    testWidgets('legend never invents a multiplier when the node reports none', (tester) async {
      await tester.pumpWidget(_buildScreen(zones: []));
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Data Desert (unavailable)'), findsOneWidget);
      expect(find.text('Sparse (unavailable)'), findsOneWidget);
      expect(find.text('Covered (unavailable)'), findsOneWidget);
      expect(find.textContaining('2×'), findsNothing);
      expect(find.textContaining('1.5×'), findsNothing);
    });

    testWidgets('Start Collecting Here CTA button is present', (tester) async {
      await tester.pumpWidget(_buildScreen());
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Start Collecting Here'), findsOneWidget);
    });

    testWidgets('FAB shows my_location icon when location is loaded', (tester) async {
      await tester.pumpWidget(_buildScreen(position: _fakePosition()));
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byIcon(Icons.my_location), findsOneWidget);
    });

    testWidgets('no uncaught exception when user position is available', (tester) async {
      await tester.pumpWidget(_buildScreen(position: _fakePosition()));
      await tester.pump(const Duration(milliseconds: 100));

      expect(tester.takeException(), isNull);
    });

    testWidgets('the map marks the rough cell, never the precise fix', (
      tester,
    ) async {
      await tester.pumpWidget(_buildScreen(position: _fakePosition()));
      await tester.pump(const Duration(milliseconds: 100));
      final points = tester
          .widgetList<MarkerLayer>(find.byType(MarkerLayer))
          .expand((layer) => layer.markers)
          .where((marker) => marker.width == 36)
          .map((marker) => marker.point)
          .toList();
      expect(points, [const LatLng(37.8, -122.4)]);
    });

    testWidgets('no uncaught exception when user position is null', (tester) async {
      await tester.pumpWidget(_buildScreen());
      await tester.pump(const Duration(milliseconds: 100));

      expect(tester.takeException(), isNull);
    });

    testWidgets('zone markers are keyed and can be tapped', (tester) async {
      await tester.pumpWidget(_buildScreen());
      await tester.pump(const Duration(milliseconds: 100));

      // Each zone GestureDetector is keyed by lat/lng for reliable test targeting
      final desertKey = find.byKey(const ValueKey('zone_39.8_-98.5'));
      expect(desertKey, findsOneWidget);

      await tester.tap(desertKey, warnIfMissed: false);
      // Drain flutter_map tap-debounce timer (~250ms)
      await tester.pump(const Duration(milliseconds: 300));

      expect(tester.takeException(), isNull);
    });

    testWidgets('zone sheet shows the node multiplier and promises nothing', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showModalBottomSheet<void>(
                  context: context,
                  builder: (_) => const ZoneDetailSheet(
                    zone: CoverageZone(
                      lat: 39.8,
                      lng: -98.5,
                      radius: 30,
                      type: 'desert',
                      color: Colors.red,
                      rewardMultiplier: 2.0,
                    ),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(find.text('2× (as the node reports)'), findsOneWidget);
      expect(find.text('Data Desert — few or no stations'), findsOneWidget);
      expect(find.textContaining('Deploy'), findsNothing);
      expect(find.textContaining('highest rewards'), findsNothing);
      expect(find.textContaining('WRF'), findsNothing);

      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      expect(find.text('Close'), findsNothing);
    });

    testWidgets('empty zones list renders without error', (tester) async {
      await tester.pumpWidget(_buildScreen(zones: []));
      await tester.pump(const Duration(milliseconds: 100));

      expect(tester.takeException(), isNull);
      expect(find.text('Data Desert Map'), findsOneWidget);
    });

    testWidgets('API error shows snackbar and hides progress indicator', (tester) async {
      final failDio = Dio(BaseOptions(baseUrl: 'http://test.local'));
      failDio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            handler.reject(
              DioException(
                requestOptions: options,
                type: DioExceptionType.connectionTimeout,
              ),
            );
          },
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            apiClientProvider.overrideWithValue(ApiClient(dio: failDio)),
            locationServiceProvider.overrideWithValue(_FakeLocationService()),
          ],
          child: const MaterialApp(home: DataDesertMapScreen()),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Could not load coverage data'), findsOneWidget);
      // Loading bar gone
      expect(find.byType(LinearProgressIndicator), findsNothing);
    });
  });

  group('formatRewardMultiplier', () {
    test('null is unavailable, never a number', () {
      expect(formatRewardMultiplier(null), 'unavailable');
    });
    test('formats the node value', () {
      expect(formatRewardMultiplier(1.5), '1.5×');
      expect(formatRewardMultiplier(1.0), '1×');
    });
  });

  group('CoverageZone.fromJson', () {
    test('returns null when lat is missing', () {
      expect(CoverageZone.fromJson({'lng': -98.5}), isNull);
    });

    test('returns null when lng is missing', () {
      expect(CoverageZone.fromJson({'lat': 39.8}), isNull);
    });

    test('parses desert zone correctly', () {
      final zone = CoverageZone.fromJson({
        'lat': 39.8,
        'lng': -98.5,
        'radius': 50.0,
        'type': 'desert',
        'rewardMultiplier': 2.0,
      });
      expect(zone, isNotNull);
      expect(zone!.type, 'desert');
      expect(zone.rewardMultiplier, 2.0);
      expect(zone.radius, 50.0);
      expect(zone.lat, 39.8);
      expect(zone.lng, -98.5);
    });

    test('defaults to radius 30 when omitted', () {
      final zone = CoverageZone.fromJson({'lat': 1.0, 'lng': 2.0});
      expect(zone!.radius, 30.0);
    });

    test('accepts multiplier field as fallback for rewardMultiplier', () {
      final zone = CoverageZone.fromJson({
        'lat': 1.0,
        'lng': 2.0,
        'type': 'sparse',
        'multiplier': 1.5,
      });
      expect(zone!.rewardMultiplier, 1.5);
    });

    test('a missing, blank or new type is unknown, not a data desert', () async {
      for (final type in [null, '', 'unknown', 'something-new']) {
        final zone = CoverageZone.fromJson({'lat': 1.0, 'lng': 2.0, 'type': ?type});
        expect(zone!.type, 'unknown', reason: 'type=$type');
        expect(zone.color, AppColors.textSecondary, reason: 'type=$type');
      }
    });

    testWidgets('an unknown zone says so when tapped', (tester) async {
      final zone = CoverageZone.fromJson({'lat': 1.0, 'lng': 2.0})!;
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: ZoneDetailSheet(zone: zone))));
      expect(find.text('Coverage not reported'), findsOneWidget);
      expect(find.textContaining('Data Desert'), findsNothing);
      expect(find.text(kMultiplierUnavailable), findsOneWidget);
    });
  });
}
