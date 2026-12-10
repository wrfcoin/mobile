// Renders the PR screenshots. Skipped by default, because text rendering differs
// per platform. To regenerate:
//   flutter test --update-goldens --dart-define=SKY_SCREENSHOTS=true \
//     test/features/sky_view/sky_view_screenshots_test.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:dio/dio.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wrfcoin_mobile/features/sky_view/data/sky_aircraft.dart';
import 'package:wrfcoin_mobile/features/sky_view/data/sky_aircraft_source.dart';
import 'package:wrfcoin_mobile/features/sky_view/data/sky_precise_location.dart';
import 'package:wrfcoin_mobile/features/sky_view/data/sky_satellites.dart';
import 'package:wrfcoin_mobile/features/sky_view/data/sky_sensors.dart';
import 'package:wrfcoin_mobile/features/sky_view/data/sky_star_catalog.dart';
import 'package:wrfcoin_mobile/features/sky_view/domain/sky_attitude.dart';
import 'package:wrfcoin_mobile/features/sky_view/domain/sky_observer.dart';
import 'package:wrfcoin_mobile/features/weather/data/weather_location_resolver.dart';
import 'package:wrfcoin_mobile/features/weather/domain/models/coarse_location.dart';
import 'package:wrfcoin_mobile/features/weather/presentation/screens/ar_viewer_screen.dart';

const _enabled = bool.fromEnvironment('SKY_SCREENSHOTS');

class _Sensors extends SkySensors {
  final rotation = StreamController<RotationVectorSample>.broadcast();
  @override
  Stream<RotationVectorSample> get rotationVector => rotation.stream;
}

class _Fixture implements AircraftSource {
  @override
  Future<AircraftSnapshot> fetch(
    CoarseLocation cell, {
    CancelToken? cancel,
  }) async => AircraftSnapshot(
    DateTime.utc(2027, 1, 15, 5),
    parseReadsbAircraft(
      jsonDecode(
        File('test/features/sky_view/fixtures/adsb_screenshot_sample.json')
            .readAsStringSync(),
      ),
    ),
  );
}

/// The recorded CelesTrak groups; never the network.
class _Groups implements SatelliteSource {
  @override
  Future<String> fetchGroup(String group, {CancelToken? cancel}) async =>
      File('test/features/sky_view/fixtures/celestrak_${group}_sample.tle')
          .readAsStringSync();
}

/// Precise location denied (null) or granted (a fix inside the cell).
class _Precise implements SkyPreciseLocationSource {
  const _Precise(this.fix);
  final PreciseObserver? fix;
  @override
  SkyPreciseRead read() => SkyPreciseRead(Future.value(fix), () {});
}

class _Resolver extends WeatherLocationResolver {
  @override
  Future<WeatherLocationResult> resolve() async =>
      WeatherLocationResult.located(CoarseLocation.round(37.8, -122.4));
}

Future<void> _loadRoboto() async {
  final flutterRoot =
      Platform.environment['FLUTTER_ROOT'] ?? '/home/tony/flutter';
  final loader = FontLoader('Roboto')
    ..addFont(
      File('$flutterRoot/bin/cache/artifacts/material_fonts/Roboto-Regular.ttf')
          .readAsBytes()
          .then((b) => ByteData.sublistView(b)),
    );
  await loader.load();
  final icons = FontLoader('MaterialIcons')
    ..addFont(
      File(
        '$flutterRoot/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
      ).readAsBytes().then((b) => ByteData.sublistView(b)),
    );
  await icons.load();
}

void main() {
  for (final (name, size, aircraft) in const [
    ('phone-390', Size(390, 844), false),
    ('desktop-1280', Size(1280, 800), false),
    ('aircraft-phone-390', Size(390, 844), true),
    ('aircraft-desktop-1280', Size(1280, 800), true),
    ('aircraft-notice-phone-390', Size(390, 844), false),
    // Same scene, precise location allowed: no "approximate directions" note.
    ('aircraft-precise-phone-390', Size(390, 844), true),
    ('satellites-phone-390', Size(390, 844), false),
    ('satellites-desktop-1280', Size(1280, 800), false),
    ('satellites-notice-phone-390', Size(390, 844), false),
  ]) {
    final satellites = name.startsWith('satellites');
    testWidgets('sky view $name', skip: !_enabled, (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(_loadRoboto);
      SharedPreferences.setMockInitialValues({
        if (aircraft) 'sky_view.aircraft': true,
        if (aircraft) 'sky_view.aircraft_notice_v1': true,
        if (satellites && !name.contains('notice')) 'sky_view.satellites': true,
        if (satellites && !name.contains('notice'))
          'sky_view.satellite_notice_v1': true,
      });
      forgetSkyStarCatalog();
      const channel = MethodChannel('flutter.baseflow.com/geolocator');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async => 2);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final sensors = _Sensors();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            skySensorsProvider.overrideWithValue(sensors),
            // An evening with Orion and Sirius rising in the southeast.
            // Satellites: dawn on 10 December 2026, the ISS 67° up (the
            // recorded element sets are from then).
            skyClockProvider.overrideWithValue(
              () => satellites
                  ? DateTime.utc(2026, 12, 10, 14, 58, 12)
                  : DateTime.utc(2027, 1, 15, 5),
            ),
            weatherLocationResolverProvider.overrideWithValue(_Resolver()),
            skyAircraftSourceProvider.overrideWithValue(_Fixture()),
            // aircraft-* without "precise": permission denied, the fallback.
            skyPreciseLocationSourceProvider.overrideWithValue(
              _Precise(
                name.contains('precise')
                    ? const PreciseObserver(37.7612, -122.4271)
                    : null,
              ),
            ),
            skySatelliteSourceProvider.overrideWithValue(_Groups()),
          ],
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: ThemeData(fontFamily: 'Roboto', brightness: Brightness.dark),
            home: const ArViewerScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Upright, tilted 35 degrees up, facing south-southeast (true 165).
      final az = -(165 - 13.2) * math.pi / 360;
      final alt = (90 + 35) * math.pi / 360;
      sensors.rotation.add(
        RotationVectorSample(
          // Satellites: straight up, where the ISS passes.
          satellites
              ? const Quat(0, 1, 0, 0)
              : Quat(
                  math.cos(az) * math.cos(alt),
                  math.cos(az) * math.sin(alt),
                  math.sin(az) * math.sin(alt),
                  math.sin(az) * math.cos(alt),
                ),
          3,
          -1,
          0,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      if (name.contains('notice')) {
        await tester.tap(
          find.byTooltip(satellites ? 'Show satellites' : 'Show live aircraft'),
        );
        await tester.pumpAndSettle();
      }
      await expectLater(
        // A dialog lives above the screen, in the app's overlay.
        name.contains('notice')
            ? find.byType(MaterialApp)
            : find.byType(ArViewerScreen),
        matchesGoldenFile('../../../docs/screenshots/sky-view/$name.png'),
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await sensors.rotation.close();
    });
  }
}
