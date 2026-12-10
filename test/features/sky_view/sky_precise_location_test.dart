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
          if (sendFix) {
            events.success({..._fix, 'altitude_accuracy': altitudeAccuracy});
          }
        },
        onCancel: (arguments) => cancels++,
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

  test('cancel while waiting for a fix stops the native request', () async {
    final platform = _Platform(permission: 2, sendFix: false);
    final read = source.read();
    await pumpEventQueue();
    expect(platform.listens, 1);
    expect(platform.cancels, 0);
    read.cancel();
    expect(await read.result, isNull);
    await pumpEventQueue();
    expect(platform.cancels, 1);
    // A fix the platform still sends is not delivered.
    platform.sink?.success(_fix);
    await pumpEventQueue();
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
