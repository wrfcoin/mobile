import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wrfcoin_mobile/features/sky_view/data/sky_precise_location.dart';

/// The platform side of geolocator, answered by the test.
void _platform({
  required int permission,
  int accuracyStatus = 1,
  bool servicesOn = true,
  double altitudeAccuracy = 5,
  List<String>? calls,
}) {
  const channel = MethodChannel('flutter.baseflow.com/geolocator');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (call) async {
    calls?.add(call.method);
    return switch (call.method) {
      'checkPermission' => permission,
      'getLocationAccuracy' => accuracyStatus,
      'isLocationServiceEnabled' => servicesOn,
      'getCurrentPosition' => <String, Object?>{
        'latitude': 37.8123,
        'longitude': -122.4321,
        'altitude': 42.0,
        'altitude_accuracy': altitudeAccuracy,
        'accuracy': 4.0,
        'timestamp': 0,
      },
      _ => null,
    };
  });
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const source = GeolocatorPreciseLocationSource();

  test('permission granted and precise: the fix, with its height', () async {
    _platform(permission: 2);
    final fix = await source.read();
    expect(fix, isNotNull);
    expect(fix!.latitude, 37.8123);
    expect(fix.longitude, -122.4321);
    expect(fix.height, 42.0);
  });

  test('a poor height reads as 0', () async {
    _platform(permission: 2, altitudeAccuracy: 0);
    expect((await source.read())!.height, 0);
  });

  test('permission denied: no fix, and no position is asked for', () async {
    final calls = <String>[];
    _platform(permission: 0, calls: calls);
    expect(await source.read(), isNull);
    expect(calls, isNot(contains('getCurrentPosition')));
    expect(calls, isNot(contains('requestPermission')));
  });

  test('Android "approximate" only: no fix', () async {
    final calls = <String>[];
    _platform(permission: 2, accuracyStatus: 0, calls: calls);
    expect(await source.read(), isNull);
    expect(calls, isNot(contains('getCurrentPosition')));
  });

  test('location services off: no fix', () async {
    _platform(permission: 3, servicesOn: false);
    expect(await source.read(), isNull);
  });
}
