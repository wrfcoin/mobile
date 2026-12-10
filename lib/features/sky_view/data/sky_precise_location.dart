import 'dart:async';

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

  /// How long after starting updates the native stop is held back, unless a
  /// position or error arrives first (which proves the request registered).
  ///
  /// The Android plugin (geolocator_android 5.1.1) registers for updates only
  /// after an asynchronous location-settings check. A stop that lands before
  /// that check finishes removes nothing, and the late registration is never
  /// removed. Holding the stop until the request has registered closes that
  /// race in practice. The caller is answered at once either way, and nothing
  /// the platform sends after a cancel is used.
  static const registerGrace = Duration(seconds: 3);

  @override
  SkyPreciseRead read() {
    final done = Completer<PreciseObserver?>();
    var cancelled = false, registered = false;
    StreamSubscription<Position>? updates;
    Timer? grace;

    // Cancelling the last listener stops the native location request; only
    // once the request has registered (see [registerGrace]).
    void stopNative() {
      if (!registered) return;
      grace?.cancel();
      grace = null;
      final subscription = updates;
      updates = null;
      unawaited(subscription?.cancel());
    }

    void finish(PreciseObserver? fix) {
      if (!done.isCompleted) done.complete(fix);
      stopNative();
    }

    /// The platform answered, so its request is registered.
    void heard(PreciseObserver? fix) {
      registered = true;
      // After a cancel, [done] is complete and this fix is dropped.
      finish(fix);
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
        // cancelled, which removes the native request.
        updates =
            Geolocator.getPositionStream(
              locationSettings: const LocationSettings(
                accuracy: LocationAccuracy.high,
                timeLimit: timeLimit,
              ),
            ).listen(
              (position) => heard(_observer(position)),
              onError: (Object _) => heard(null),
              onDone: () => heard(null),
              cancelOnError: true,
            );
        grace = Timer(registerGrace, () {
          grace = null;
          registered = true;
          // Cancelled meanwhile: the held-back stop runs now.
          if (done.isCompleted) stopNative();
        });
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
