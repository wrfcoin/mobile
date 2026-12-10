import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wrfcoin_mobile/features/sky_view/data/sky_aircraft.dart';
import 'package:wrfcoin_mobile/features/sky_view/data/sky_aircraft_source.dart';
import 'package:wrfcoin_mobile/features/sky_view/data/sky_precise_location.dart';
import 'package:wrfcoin_mobile/features/sky_view/data/sky_sensors.dart';
import 'package:wrfcoin_mobile/features/sky_view/data/sky_star_catalog.dart';
import 'package:wrfcoin_mobile/features/sky_view/domain/sky_aircraft_position.dart';
import 'package:wrfcoin_mobile/features/sky_view/domain/sky_attitude.dart';
import 'package:wrfcoin_mobile/features/sky_view/domain/sky_observer.dart';
import 'package:wrfcoin_mobile/features/sky_view/presentation/sky_map_painter.dart';
import 'package:wrfcoin_mobile/features/weather/domain/models/coarse_location.dart';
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

/// Serves the recorded-shape fixture, stamped with the test clock.
class _FixtureSource implements AircraftSource {
  _FixtureSource(this.now);
  final DateTime Function() now;
  final cells = <CoarseLocation>[];
  Object? failWith;
  final _body = jsonDecode(
    File('test/features/sky_view/fixtures/adsb_point_sample.json')
        .readAsStringSync(),
  );

  @override
  Future<AircraftSnapshot> fetch(
    CoarseLocation cell, {
    CancelToken? cancel,
  }) async {
    cells.add(cell);
    if (failWith case final error?) throw error;
    return AircraftSnapshot(now(), parseReadsbAircraft(_body));
  }
}

/// A phone that grants precise location: the fix lies inside the typed cell.
class _PreciseFix implements SkyPreciseLocationSource {
  int reads = 0;
  @override
  SkyPreciseRead read() {
    reads++;
    return SkyPreciseRead(
      Future.value(const PreciseObserver(37.8123, -122.4321)),
      () {},
    );
  }
}

/// A slow GPS: each read waits until the test delivers the fix, and records
/// whether the screen cancelled it first.
class _SlowFix implements SkyPreciseLocationSource {
  final pending = <Completer<PreciseObserver?>>[];
  int cancels = 0;
  @override
  SkyPreciseRead read() {
    final fix = Completer<PreciseObserver?>();
    pending.add(fix);
    return SkyPreciseRead(fix.future, () => cancels++);
  }

  /// The fix arrives now, whether or not anyone still wants it.
  void deliverAll() {
    for (final fix in pending) {
      if (!fix.isCompleted) {
        fix.complete(const PreciseObserver(37.8123, -122.4321));
      }
    }
  }
}

/// Records every request the real adsb.lol source makes; never the network.
class _Wire implements HttpClientAdapter {
  final uris = <Uri>[];
  final _body = File('test/features/sky_view/fixtures/adsb_point_sample.json')
      .readAsStringSync();

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    uris.add(options.uri);
    return ResponseBody.fromString(
      _body,
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late _Sensors sensors;
  late _NoHttp noHttp;
  late DateTime now;
  late _FixtureSource source;

  setUp(() {
    sensors = _Sensors();
    now = DateTime.utc(2027, 1, 15, 5);
    source = _FixtureSource(() => now);
    noHttp = _NoHttp();
    HttpOverrides.global = noHttp;
    SharedPreferences.setMockInitialValues({});
    forgetSkyStarCatalog();
  });
  tearDown(() async {
    HttpOverrides.global = null;
    await sensors.rotation.close();
  });

  Future<void> mount(
    WidgetTester tester, {
    bool realSource = false,
    AircraftSource? feed,
    SkyPreciseLocationSource? precise,
  }) async {
    const channel = MethodChannel('flutter.baseflow.com/geolocator');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    // Permission denied: the person types the location instead.
    messenger.setMockMethodCallHandler(channel, (call) async => 0);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          skySensorsProvider.overrideWithValue(sensors),
          skyClockProvider.overrideWithValue(() => now),
          if (!realSource)
            skyAircraftSourceProvider.overrideWithValue(feed ?? source),
          if (precise != null)
            skyPreciseLocationSourceProvider.overrideWithValue(precise),
        ],
        child: const MaterialApp(home: ArViewerScreen()),
      ),
    );
    await tester.pump();
    // Decline the location prompt.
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
    // Straight up.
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
    await tester.tap(find.byTooltip('Show live aircraft'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Show aircraft'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
  }

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
  }

  testWidgets('off by default: no requests, nothing drawn, offline wording', (
    tester,
  ) async {
    // The real adsb.lol source, behind an HTTP override that fails loudly.
    await mount(tester, realSource: true);
    await enterLocation(tester);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(seconds: 15));
    }
    expect(noHttp.calls, 0);
    expect(painter(tester).aircraft, isEmpty);
    expect(find.textContaining('Aircraft ('), findsNothing);
    await tester.tap(find.byTooltip('About this map'));
    await tester.pumpAndSettle();
    expect(find.textContaining('never leaves this phone'), findsOneWidget);
    expect(
      find.textContaining('Live aircraft and satellites are off'),
      findsOneWidget,
    );
    await unmount(tester);
  });

  testWidgets('declining the notice keeps the layer off', (tester) async {
    await mount(tester);
    await enterLocation(tester);
    await tester.tap(find.byTooltip('Show live aircraft'));
    await tester.pumpAndSettle();
    expect(find.textContaining('rounded to 0.1°'), findsOneWidget);
    expect(find.textContaining('ODbL'), findsOneWidget);
    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 30));
    expect(source.cells, isEmpty);
    expect(find.byTooltip('Show live aircraft'), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('sky_view.aircraft'), isNull);
    await unmount(tester);
  });

  testWidgets('on: asks for the coarse cell, draws planes, credits adsb.lol', (
    tester,
  ) async {
    await mount(tester);
    await enterLocation(tester);
    await turnOn(tester);
    expect(source.cells, [CoarseLocation.round(37.8, -122.4)]);
    final drawn = painter(tester).aircraft;
    expect(drawn.map((f) => f.report.hex), containsAll(['fff001', 'fff002']));
    expect(
      find.textContaining('Aircraft (adsb.lol, ODbL): ${drawn.length} above'),
      findsOneWidget,
    );
    // Refreshes on the timer, not faster.
    await tester.pump(const Duration(seconds: 14));
    expect(source.cells, hasLength(1));
    await tester.pump(const Duration(seconds: 1));
    expect(source.cells, hasLength(2));
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('sky_view.aircraft'), isTrue);
    expect(prefs.getBool('sky_view.aircraft_notice_v1'), isTrue);
    // About now says the map uses the network.
    await tester.tap(find.byTooltip('About this map'));
    await tester.pumpAndSettle();
    expect(find.textContaining('layers use the network'), findsOneWidget);
    expect(find.textContaining('never leaves this phone'), findsNothing);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    // Off stops requests at once.
    await tester.tap(find.byTooltip('Hide aircraft'));
    await tester.pump();
    final calls = source.cells.length;
    await tester.pump(const Duration(minutes: 2));
    expect(source.cells, hasLength(calls));
    expect(painter(tester).aircraft, isEmpty);
    await unmount(tester);
  });

  testWidgets(
    'a precise fix places planes but the request names only the cell',
    (tester) async {
      final wire = _Wire();
      final precise = _PreciseFix();
      await mount(
        tester,
        feed: AdsbLolAircraftSource(
          dio: Dio()..httpClientAdapter = wire,
          clock: () => now,
        ),
        precise: precise,
      );
      await enterLocation(tester);
      // Stars alone never ask for the precise fix.
      expect(precise.reads, 0);
      await turnOn(tester);
      await tester.pump(const Duration(milliseconds: 600));
      expect(precise.reads, 1);
      for (var i = 0; i < 3; i++) {
        now = now.add(const Duration(seconds: 15));
        await tester.pump(const Duration(seconds: 15));
      }
      expect(wire.uris, isNotEmpty);
      for (final uri in wire.uris) {
        expect(uri.toString(), 'https://api.adsb.lol/v2/point/37.8/-122.4/40');
        // Not one digit of the precise fix beyond the 0.1° cell.
        expect(uri.toString(), isNot(contains('37.81')));
        expect(uri.toString(), isNot(contains('122.43')));
        expect(uri.query, isEmpty);
      }
      // The drawn plane is placed from the precise fix, not the cell centre.
      final drawn = painter(tester).aircraft
          .firstWhere((f) => f.report.hex == 'fff007');
      final snapshot = AircraftSnapshot(
        now,
        parseReadsbAircraft(
          jsonDecode(
            File('test/features/sky_view/fixtures/adsb_point_sample.json')
                .readAsStringSync(),
          ),
        ),
      );
      final cell = CoarseLocation.round(37.8, -122.4);
      SkyAircraftFix placed(PreciseObserver? observer) => placeAircraft(
        snapshot,
        now,
        cell,
        precise: observer,
      ).firstWhere((f) => f.report.hex == 'fff007');
      final exact = placed(const PreciseObserver(37.8123, -122.4321));
      final rough = placed(null);
      expect((exact.look.azimuth - rough.look.azimuth).abs(), greaterThan(5));
      expect(drawn.look.azimuth, closeTo(exact.look.azimuth, 2));
      expect(drawn.look.elevation, closeTo(exact.look.elevation, 1));
      expect(
        find.byKey(const ValueKey('sky-aircraft-approximate')),
        findsNothing,
      );
      await unmount(tester);
    },
  );

  testWidgets(
    'location permission denied: cell centre and the approximate note',
    (tester) async {
      // The real precise source, behind a platform that denies permission.
      await mount(tester);
      await enterLocation(tester);
      await turnOn(tester);
      await tester.pump(const Duration(milliseconds: 600));
      expect(source.cells, [CoarseLocation.round(37.8, -122.4)]);
      expect(
        find.byKey(const ValueKey('sky-aircraft-approximate')),
        findsOneWidget,
      );
      expect(find.textContaining('Approximate directions'), findsOneWidget);
      // Off hides the note with the layer.
      await tester.tap(find.byTooltip('Hide aircraft'));
      await tester.pump();
      expect(find.textContaining('Approximate directions'), findsNothing);
      await unmount(tester);
    },
  );

  testWidgets('a slow fix is cancelled when the layer goes off, and ignored', (
    tester,
  ) async {
    final slow = _SlowFix();
    await mount(tester, precise: slow);
    await enterLocation(tester);
    expect(slow.pending, isEmpty);
    await turnOn(tester);
    expect(slow.pending, hasLength(1));
    expect(slow.cancels, 0);
    // Off while the fix is still being acquired: the request is stopped.
    await tester.tap(find.byTooltip('Hide aircraft'));
    await tester.pump();
    expect(slow.cancels, 1);
    // Nothing new starts while the layer is off.
    for (var i = 0; i < 6; i++) {
      now = now.add(const Duration(seconds: 15));
      await tester.pump(const Duration(seconds: 15));
    }
    expect(slow.pending, hasLength(1));
    // Back on: a new read starts; the old fix then arrives late.
    await tester.tap(find.byTooltip('Show live aircraft'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(slow.pending, hasLength(2));
    slow.pending.first.complete(const PreciseObserver(37.8123, -122.4321));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    // Still placed from the cell: the late fix was not used.
    expect(
      find.byKey(const ValueKey('sky-aircraft-approximate')),
      findsOneWidget,
    );
    // Pausing the app also cancels the read in flight.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(slow.cancels, 2);
    slow.deliverAll();
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await unmount(tester);
  });

  testWidgets('a hidden map makes no requests and resumes after', (
    tester,
  ) async {
    await mount(tester);
    await enterLocation(tester);
    await turnOn(tester);
    final before = source.cells.length;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    await tester.pump(const Duration(minutes: 3));
    expect(source.cells, hasLength(before));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(source.cells, hasLength(before + 1));
    await unmount(tester);
  });

  testWidgets('a page or dialog over the map stops requests', (tester) async {
    await mount(tester);
    await enterLocation(tester);
    await turnOn(tester);
    expect(source.cells, hasLength(1));
    // The app stays resumed; only the route on top changes.
    await tester.tap(find.byTooltip('Location and compass'));
    await tester.pumpAndSettle();
    for (var i = 0; i < 4; i++) {
      now = now.add(const Duration(seconds: 15));
      await tester.pump(const Duration(seconds: 15));
    }
    expect(source.cells, hasLength(1));
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(source.cells, hasLength(2));
    await unmount(tester);
  });

  testWidgets('positions age out when the feed goes quiet', (tester) async {
    await mount(tester);
    await enterLocation(tester);
    await turnOn(tester);
    expect(painter(tester).aircraft, isNotEmpty);
    source.failWith = const AircraftFeedError(503);
    now = now.add(const Duration(seconds: 61));
    await tester.pump(const Duration(seconds: 15));
    await tester.pump(const Duration(milliseconds: 600));
    expect(painter(tester).aircraft, isEmpty);
    expect(find.textContaining('unavailable, retrying'), findsOneWidget);
    await unmount(tester);
  });

  testWidgets('the daily limit stops requests until Retry-After', (
    tester,
  ) async {
    await mount(tester);
    await enterLocation(tester);
    source.failWith = const AircraftRateLimited(Duration(minutes: 10));
    await turnOn(tester);
    expect(source.cells, hasLength(1));
    expect(find.textContaining('daily limit'), findsOneWidget);
    for (var i = 0; i < 8; i++) {
      now = now.add(const Duration(seconds: 15));
      await tester.pump(const Duration(seconds: 15));
    }
    expect(source.cells, hasLength(1));
    source.failWith = null;
    now = now.add(const Duration(minutes: 9));
    await tester.pump(const Duration(seconds: 15));
    expect(source.cells, hasLength(2));
    await unmount(tester);
  });

  testWidgets('the daily limit survives closing and reopening the map', (
    tester,
  ) async {
    await mount(tester);
    await enterLocation(tester);
    source.failWith = const AircraftRateLimited(Duration(minutes: 10));
    await turnOn(tester);
    expect(source.cells, hasLength(1));
    await unmount(tester);
    await tester.pump(const Duration(milliseconds: 100));

    // Back two minutes later: the switch is restored, the limit is not over.
    source.failWith = null;
    now = now.add(const Duration(minutes: 2));
    await mount(tester);
    await enterLocation(tester);
    for (var i = 0; i < 4; i++) {
      now = now.add(const Duration(seconds: 15));
      await tester.pump(const Duration(seconds: 15));
    }
    expect(source.cells, hasLength(1));
    expect(find.textContaining('daily limit'), findsOneWidget);

    // Once Retry-After has passed, polling starts again and clears the limit.
    now = now.add(const Duration(minutes: 8));
    await tester.pump(const Duration(seconds: 15));
    expect(source.cells, hasLength(2));
    expect(find.textContaining('daily limit'), findsNothing);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getInt('sky_view.aircraft_limited_until_v1'), isNull);
    await unmount(tester);
  });

  testWidgets('a stored limit far in the future waits at most a day', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'sky_view.aircraft': true,
      'sky_view.aircraft_notice_v1': true,
      'sky_view.aircraft_limited_until_v1': DateTime.utc(2030)
          .millisecondsSinceEpoch,
    });
    await mount(tester);
    await enterLocation(tester);
    expect(source.cells, isEmpty);
    expect(find.textContaining('daily limit'), findsOneWidget);
    now = now.add(const Duration(hours: 24, seconds: 1));
    await tester.pump(const Duration(seconds: 15));
    expect(source.cells, hasLength(1));
    await unmount(tester);
  });

  testWidgets('a saved "on" without the notice stays off', (tester) async {
    SharedPreferences.setMockInitialValues({'sky_view.aircraft': true});
    await mount(tester);
    await enterLocation(tester);
    await tester.pump(const Duration(seconds: 30));
    expect(source.cells, isEmpty);
    expect(find.byTooltip('Show live aircraft'), findsOneWidget);
    await unmount(tester);
  });

  testWidgets('a saved "on" with the notice seen resumes polling', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'sky_view.aircraft': true,
      'sky_view.aircraft_notice_v1': true,
    });
    await mount(tester);
    expect(source.cells, isEmpty); // No location yet: nothing to ask about.
    await enterLocation(tester);
    expect(source.cells, hasLength(1));
    await unmount(tester);
  });
}
