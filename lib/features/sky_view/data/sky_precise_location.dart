import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';

import '../domain/sky_observer.dart';

/// One running read of the precise fix. [cancel] stops the platform's
/// location request (if one has started) and completes [result] with null;
/// after it, no request is started and no fix is delivered.
class SkyPreciseRead {
  SkyPreciseRead(this.result, this._cancel);

  /// The fix, or null: none available, or cancelled.
  final Future<PreciseObserver?> result;
  final void Function() _cancel;

  void cancel() => _cancel();
}

/// Reads the phone's precise position for aircraft directions. Never asks for
/// permission (the map's own prompt does that) and never throws.
abstract class SkyPreciseLocationSource {
  /// Starts a read. The result is null when the phone will not give a precise
  /// fix: no permission, Android "approximate" location only, location off,
  /// or no fix in time.
  SkyPreciseRead read();
}

class GeolocatorPreciseLocationSource implements SkyPreciseLocationSource {
  const GeolocatorPreciseLocationSource();

  /// How long one read may take. Short: a read that finds nothing gives up
  /// and the map uses the cell.
  static const timeLimit = Duration(seconds: 10);

  /// The update request. On Android it goes through the platform
  /// LocationManager, not Play services' fused provider.
  ///
  /// Why: in geolocator_android 5.1.1 the fused client registers only after
  /// an asynchronous location-settings check, so a stop that lands during the
  /// check removes nothing and the late registration is never removed. The
  /// LocationManager client registers synchronously while the stream is
  /// being listened to, on the main thread, before any stop can run, so
  /// cancelling the subscription always removes it.
  static LocationSettings get settings =>
      defaultTargetPlatform == TargetPlatform.android
      ? AndroidSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: timeLimit,
          forceLocationManager: true,
        )
      : const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: timeLimit,
        );

  @override
  SkyPreciseRead read() {
    final done = Completer<PreciseObserver?>();
    var cancelled = false;
    StreamSubscription<Position>? updates;

    void finish(PreciseObserver? fix) {
      final subscription = updates;
      updates = null;
      // Cancelling the last listener stops the native location request.
      unawaited(subscription?.cancel());
      if (!done.isCompleted) done.complete(fix);
    }

    Future<void> run() async {
      try {
        final permission = await Geolocator.checkPermission();
        if (cancelled) return;
        if (permission != LocationPermission.whileInUse &&
            permission != LocationPermission.always) {
          return finish(null);
        }
        // Android 12+: "approximate" grants only a coarse fix. Treat it as no
        // precise fix rather than place planes from a fuzzed position.
        final accuracy = await Geolocator.getLocationAccuracy();
        if (cancelled) return;
        if (accuracy != LocationAccuracyStatus.precise) return finish(null);
        final servicesOn = await Geolocator.isLocationServiceEnabled();
        if (cancelled) return;
        if (!servicesOn) return finish(null);
        // A stream rather than getCurrentPosition: its subscription can be
        // cancelled, which removes the native request (see [settings]).
        updates = Geolocator.getPositionStream(locationSettings: settings)
            .listen(
              (position) => finish(_observer(position)),
              onError: (Object _) => finish(null),
              onDone: () => finish(null),
              cancelOnError: true,
            );
      } catch (_) {
        // Deliberately silent: no log line, the error could carry the fix.
        finish(null);
      }
    }

    unawaited(run());
    return SkyPreciseRead(done.future, () {
      cancelled = true;
      finish(null);
    });
  }

  static PreciseObserver? _observer(Position position) {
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
  }
}

/// Overridden in tests; the real source talks to the platform only.
final skyPreciseLocationSourceProvider = Provider<SkyPreciseLocationSource>(
  (ref) => const GeolocatorPreciseLocationSource(),
);
