import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';

import '../domain/sky_observer.dart';

/// Reads the phone's precise position for aircraft directions. Never asks for
/// permission (the map's own prompt does that) and never throws.
abstract class SkyPreciseLocationSource {
  /// The precise fix, or null when the phone will not give one: no
  /// permission, Android "approximate" location only, location off, or no fix
  /// in time.
  Future<PreciseObserver?> read();
}

class GeolocatorPreciseLocationSource implements SkyPreciseLocationSource {
  const GeolocatorPreciseLocationSource();

  static const _timeout = Duration(seconds: 15);

  @override
  Future<PreciseObserver?> read() async {
    try {
      final permission = await Geolocator.checkPermission();
      if (permission != LocationPermission.whileInUse &&
          permission != LocationPermission.always) {
        return null;
      }
      // Android 12+: "approximate" grants only a coarse fix. Treat it as no
      // precise fix rather than place planes from a fuzzed position.
      if (await Geolocator.getLocationAccuracy() !=
          LocationAccuracyStatus.precise) {
        return null;
      }
      if (!await Geolocator.isLocationServiceEnabled()) return null;
      final position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: _timeout,
        ),
      );
      if (!position.latitude.isFinite || !position.longitude.isFinite) {
        return null;
      }
      // Android reports height above the WGS84 ellipsoid, the datum the
      // aircraft's GNSS altitude uses. A missing or poor height reads as 0.
      final altitude = position.altitude;
      final usable =
          altitude.isFinite &&
          position.altitudeAccuracy > 0 &&
          position.altitudeAccuracy < 100;
      return PreciseObserver(
        position.latitude,
        position.longitude,
        height: usable ? altitude : 0,
      );
    } catch (_) {
      // Deliberately silent: no log line, the error could carry the fix.
      return null;
    }
  }
}

/// Overridden in tests; the real source talks to the platform only.
final skyPreciseLocationSourceProvider = Provider<SkyPreciseLocationSource>(
  (ref) => const GeolocatorPreciseLocationSource(),
);
