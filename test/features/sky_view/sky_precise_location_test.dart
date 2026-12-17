import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wrfcoin_mobile/features/sky_view/data/sky_precise_location.dart';

const _fix = <String, Object?>{
  'latitude': 37.8123,
  'longitude': -122.4321,
  'altitude': 42.0,
  'altitude_accuracy': 5.0,
  'accuracy': 4.0,
  'timestamp': 0,
};

/// The platform side of geolocator, answered by the test. Position updates
/// come over the event channel; [onListen] and [onCancel] say when the native
/// request would start and stop.
class _Platform {
  _Platform({
    required this.permission,
    this.accuracyStatus = 1,
    this.servicesOn = true,
    this.altitudeAccuracy = 5,
    this.sendFix = true,
    this.registerAfter,
  }) {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_methods, (call) async {
      calls.add(call.method);
      if (call.method == 'checkPermission') {
        final gate = permissionGate;
        if (gate != null) await gate.future;
      }
      return switch (call.method) {
        'checkPermission' => permission,
        'getLocationAccuracy' => accuracyStatus,
        'isLocationServiceEnabled' => servicesOn,
        _ => null,
      };
    });
    messenger.setMockStreamHandler(
      _updates,
      MockStreamHandler.inline(
        onListen: (arguments, events) {
          listens++;
          sink = events;
          listenArguments = arguments as Map?;
          final fused = listenArguments?['forceLocationManager'] != true;
          final after = registerAfter;
          if (!fused || after == null) {
            // geolocator_android's LocationManager client registers inside
            // onListen, before any stop can be handled.
            registered = true;
          } else {
            // Its fused client registers only after an asynchronous settings
            // check, whether or not a stop came first.
            Timer(after, () {
              registered = true;
              if (stoppedBeforeRegistered) leaked = true;
            });
          }
          if (sendFix) {
            events.success({..._fix, 'altitude_accuracy': altitudeAccuracy});
          }
        },
        onCancel: (arguments) {
          cancels++;
          // A stop before the registration removes nothing (the plugin race).
          if (!registered) stoppedBeforeRegistered = true;
        },
      ),
    );
    addTearDown(() {
      messenger.setMockMethodCallHandler(_methods, null);
      messenger.setMockStreamHandler(_updates, null);
    });
  }

  static const _methods = MethodChannel('flutter.baseflow.com/geolocator');
  static const _updates = EventChannel(
    'flutter.baseflow.com/geolocator_updates',
  );

  final int permission, accuracyStatus;
  final bool servicesOn, sendFix;
  final double altitudeAccuracy;
  final Duration? registerAfter;
  Map<Object?, Object?>? listenArguments;
  bool registered = false, stoppedBeforeRegistered = false, leaked = false;
  final calls = <String>[];
  Completer<void>? permissionGate;
  MockStreamHandlerEventSink? sink;
  int listens = 0, cancels = 0;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const source = GeolocatorPreciseLocationSource();

  test(
    'permission granted and precise: the fix, then the request stops',
    () async {
      final platform = _Platform(permission: 2);
      final fix = await source.read().result;
      expect(fix, isNotNull);
      expect(fix!.latitude, 37.8123);
      expect(fix.longitude, -122.4321);
      expect(fix.height, 42.0);
      await pumpEventQueue();
      expect(platform.listens, 1);
      expect(platform.cancels, 1);
    },
  );

  test('a poor height reads as 0', () async {
    _Platform(permission: 2, altitudeAccuracy: 0);
    expect((await source.read().result)!.height, 0);
  });

  test('permission denied: no fix, and no position is asked for', () async {
    final platform = _Platform(permission: 0);
    expect(await source.read().result, isNull);
    expect(platform.listens, 0);
    expect(platform.calls, isNot(contains('requestPermission')));
  });

  test('Android "approximate" only: no fix', () async {
    final platform = _Platform(permission: 2, accuracyStatus: 0);
    expect(await source.read().result, isNull);
    expect(platform.listens, 0);
  });

  test('location services off: no fix', () async {
    final platform = _Platform(permission: 3, servicesOn: false);
    expect(await source.read().result, isNull);
    expect(platform.listens, 0);
  });

  testWidgets('cancel after the platform answered stops the request at once', (
    tester,
  ) async {
    final platform = _Platform(permission: 2, sendFix: false);
    final read = source.read();
    await tester.pump();
    expect(platform.listens, 1);
    // An error from the platform proves the request registered.
    platform.sink!.error(code: 'BUSY');
    await tester.pump();
    expect(await read.result, isNull);
    expect(platform.cancels, 1);
  });

  testWidgets('cancel while waiting for a fix stops the request at once', (
    tester,
  ) async {
    final platform = _Platform(permission: 2, sendFix: false);
    final read = source.read();
    await tester.pump();
    expect(platform.listens, 1);
    read.cancel();
    expect(await read.result, isNull);
    await tester.pump();
    expect(platform.cancels, 1);
    // A fix the platform still sends is not delivered.
    platform.sink?.success(_fix);
    await tester.pump();
    expect(await read.result, isNull);
  });

  testWidgets('a stop during the settings check leaves no native request', (
    tester,
  ) async {
    // The fused provider would register 1 s after listen (the plugin race);
    // the LocationManager path registers inside listen.
    final platform = _Platform(
      permission: 2,
      sendFix: false,
      registerAfter: const Duration(seconds: 1),
    );
    final read = source.read();
    await tester.pump(const Duration(milliseconds: 100));
    expect(platform.listens, 1);
    expect(platform.listenArguments?['forceLocationManager'], isTrue);
    expect(platform.listenArguments?['foregroundNotificationConfig'], isNull);
    read.cancel();
    expect(await read.result, isNull);
    await tester.pump();
    expect(platform.cancels, 1);
    await tester.pump(const Duration(seconds: 5));
    expect(platform.leaked, isFalse);
  });

  test(
    'cancel before the permission check returns: no request starts',
    () async {
      final platform = _Platform(permission: 2)..permissionGate = Completer();
      final read = source.read();
      await pumpEventQueue();
      read.cancel();
      platform.permissionGate!.complete();
      expect(await read.result, isNull);
      await pumpEventQueue();
      expect(platform.listens, 0);
      expect(platform.calls, isNot(contains('getLocationAccuracy')));
    },
  );
}
