import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wrfcoin_mobile/features/sky_view/data/sky_satellites.dart';
import 'package:wrfcoin_mobile/features/sky_view/data/sky_sensors.dart';
import 'package:wrfcoin_mobile/features/sky_view/data/sky_star_catalog.dart';
import 'package:wrfcoin_mobile/features/sky_view/domain/sky_attitude.dart';
import 'package:wrfcoin_mobile/features/sky_view/presentation/sky_map_painter.dart';
import 'package:wrfcoin_mobile/features/weather/presentation/screens/ar_viewer_screen.dart';

class _Sensors extends SkySensors {
  final rotation = StreamController<RotationVectorSample>.broadcast();
  @override
  Stream<RotationVectorSample> get rotationVector => rotation.stream;
}

/// The real app would reach the network here; tests must not.
class _NoHttp extends HttpOverrides {
  int calls = 0;
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    calls++;
    throw StateError('tests must stay offline');
  }
}

/// Serves the recorded CelesTrak groups.
class _Groups implements SatelliteSource {
  final calls = <String>[];
  Object? failWith;
  @override
  Future<String> fetchGroup(String group, {CancelToken? cancel}) async {
    calls.add(group);
    if (failWith case final e?) throw e;
    return File('test/features/sky_view/fixtures/celestrak_${group}_sample.tle')
        .readAsStringSync();
  }
}

void main() {
  late _Sensors sensors;
  late _NoHttp noHttp;
  late DateTime now;
  late _Groups groups;

  setUp(() {
    sensors = _Sensors();
    // The ISS culminates 67° up over 37.8, -122.4 (see the Skyfield fixture).
    now = DateTime.utc(2026, 12, 10, 14, 58, 12);
    groups = _Groups();
    noHttp = _NoHttp();
    HttpOverrides.global = noHttp;
    SharedPreferences.setMockInitialValues({});
    forgetSkyStarCatalog();
  });
  tearDown(() async {
    HttpOverrides.global = null;
    await sensors.rotation.close();
  });

  Future<void> mount(WidgetTester tester, {bool realSource = false}) async {
    const channel = MethodChannel('flutter.baseflow.com/geolocator');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async => 0);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          skySensorsProvider.overrideWithValue(sensors),
          skyClockProvider.overrideWithValue(() => now),
          if (!realSource) skySatelliteSourceProvider.overrideWithValue(groups),
        ],
        child: const MaterialApp(home: ArViewerScreen()),
      ),
    );
    await tester.pump();
    if (find.text('Enter it myself').evaluate().isNotEmpty) {
      await tester.tap(find.text('Enter it myself'));
      await tester.pumpAndSettle();
    }
  }

  Future<void> enterLocation(WidgetTester tester) async {
    await tester.tap(find.byTooltip('Location and compass'));
    await tester.pumpAndSettle();
    final fields = find.byType(TextFormField);
    await tester.enterText(fields.at(0), '37.8123');
    await tester.enterText(fields.at(1), '-122.4321');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    sensors.rotation.add(
      RotationVectorSample(const Quat(0, 1, 0, 0), 3, -1, 0),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
  }

  SkyMapPainter painter(WidgetTester tester) => tester
      .widgetList<CustomPaint>(find.byType(CustomPaint))
      .map((p) => p.painter)
      .whereType<SkyMapPainter>()
      .single;

  Future<void> turnOn(WidgetTester tester) async {
    await tester.tap(find.byTooltip('Show satellites'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Show satellites').last);
    // The loader's async work runs outside fake time.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
  }

  Future<void> unmount(WidgetTester tester) =>
      tester.pumpWidget(const SizedBox.shrink());

  testWidgets('off by default: no downloads, nothing drawn', (tester) async {
    await mount(tester, realSource: true);
    await enterLocation(tester);
    await tester.pump(const Duration(minutes: 30));
    expect(noHttp.calls, 0);
    expect(painter(tester).satellites, isEmpty);
    expect(find.textContaining('Satellites ('), findsNothing);
    await unmount(tester);
  });

  testWidgets('declining the notice keeps the layer off', (tester) async {
    await mount(tester);
    await enterLocation(tester);
    await tester.tap(find.byTooltip('Show satellites'));
    await tester.pumpAndSettle();
    expect(find.textContaining('names no location'), findsOneWidget);
    expect(find.textContaining('CelesTrak (celestrak.org)'), findsOneWidget);
    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(minutes: 30));
    expect(groups.calls, isEmpty);
    await unmount(tester);
  });

  testWidgets('on: one download, the ISS overhead, cache for 2 h', (
    tester,
  ) async {
    await mount(tester);
    await enterLocation(tester);
    await turnOn(tester);
    expect(groups.calls, ['stations', 'visual']);
    final drawn = painter(tester).satellites;
    final iss = drawn.firstWhere((s) => s.isIss);
    expect(iss.elevation, closeTo(66.6, 0.1));
    expect(
      find.textContaining('Satellites (CelesTrak): ${drawn.length} above'),
      findsOneWidget,
    );
    // About says the satellite download names no location, and the
    // location promise still holds.
    await tester.tap(find.byTooltip('About this map'));
    await tester.pumpAndSettle();
    expect(find.textContaining('names no location'), findsOneWidget);
    expect(find.textContaining('never leaves this phone'), findsOneWidget);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    // A 10-minute recheck with a fresh cache downloads nothing.
    now = now.add(const Duration(minutes: 10));
    await tester.pump(const Duration(minutes: 10));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    expect(groups.calls, hasLength(2));
    // Past 2 h it downloads again.
    now = now.add(const Duration(hours: 2));
    await tester.pump(const Duration(minutes: 10));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    expect(groups.calls, hasLength(4));
    // Off stops everything.
    await tester.pump();
    await tester.tap(find.byTooltip('Hide satellites'));
    await tester.pump();
    expect(painter(tester).satellites, isEmpty);
    now = now.add(const Duration(hours: 5));
    await tester.pump(const Duration(hours: 5));
    expect(groups.calls, hasLength(4));
    await unmount(tester);
  });

  testWidgets('a hidden map does not download', (tester) async {
    await mount(tester);
    await enterLocation(tester);
    await turnOn(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    now = now.add(const Duration(hours: 3));
    await tester.pump(const Duration(hours: 3));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    expect(groups.calls, hasLength(2));
    await unmount(tester);
  });

  testWidgets('a failed download says so and does not hammer', (tester) async {
    groups.failWith = const SatelliteFeedError(503);
    await mount(tester);
    await enterLocation(tester);
    await turnOn(tester);
    expect(groups.calls, hasLength(1));
    expect(find.textContaining('download failed'), findsOneWidget);
    now = now.add(const Duration(minutes: 10));
    await tester.pump(const Duration(minutes: 10));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    expect(groups.calls, hasLength(1));
    await unmount(tester);
  });

  testWidgets('reopening the map uses the stored orbits, no new download', (
    tester,
  ) async {
    await mount(tester);
    await enterLocation(tester);
    await turnOn(tester);
    expect(groups.calls, hasLength(2));
    await unmount(tester);
    await tester.pump(const Duration(milliseconds: 100));

    // Back a minute later (the ISS is still up): the switch is restored and
    // the cache is fresh.
    now = now.add(const Duration(minutes: 1));
    await mount(tester);
    await enterLocation(tester);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump();
    expect(groups.calls, hasLength(2));
    expect(painter(tester).satellites.where((s) => s.isIss), hasLength(1));
    await unmount(tester);
  });

  testWidgets('a saved "on" without the notice stays off', (tester) async {
    SharedPreferences.setMockInitialValues({'sky_view.satellites': true});
    await mount(tester);
    await enterLocation(tester);
    await tester.pump(const Duration(minutes: 30));
    expect(groups.calls, isEmpty);
    await unmount(tester);
  });
}
