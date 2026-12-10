import 'dart:math' as math;

import 'sky_attitude.dart';

/// WGS84 ellipsoid: semi-major axis in metres and flattening.
const wgs84A = 6378137.0;
const wgs84F = 1 / 298.257223563;
const _e2 = wgs84F * (2 - wgs84F);
const _degree = math.pi / 180;

/// Metres in one international foot.
const metresPerFoot = 0.3048;

/// An Earth-centred, Earth-fixed position in metres.
class Ecef {
  final double x, y, z;
  const Ecef(this.x, this.y, this.z);

  /// From geodetic latitude and longitude in degrees (east positive) and
  /// height above the WGS84 ellipsoid in metres.
  factory Ecef.fromGeodetic(double latitude, double longitude, double height) {
    final phi = latitude * _degree, lambda = longitude * _degree;
    final sinPhi = math.sin(phi), cosPhi = math.cos(phi);
    final n = wgs84A / math.sqrt(1 - _e2 * sinPhi * sinPhi);
    return Ecef(
      (n + height) * cosPhi * math.cos(lambda),
      (n + height) * cosPhi * math.sin(lambda),
      (n * (1 - _e2) + height) * sinPhi,
    );
  }
}

/// Where a target sits as seen by one observer: true azimuth (degrees east of
/// north), elevation above the observer's geodetic horizon, slant range in
/// metres, and the east/north/up unit vector the sky map projects.
class LookAngle {
  final double azimuth, elevation, range;
  final Vec3 direction;
  const LookAngle(this.azimuth, this.elevation, this.range, this.direction);
}

/// The local east, north, up frame at one observer. Build it once per
/// location and reuse it for every target.
class LocalFrame {
  final Ecef origin;
  final double _sinPhi, _cosPhi, _sinLambda, _cosLambda;

  LocalFrame._(this.origin, double phi, double lambda)
    : _sinPhi = math.sin(phi),
      _cosPhi = math.cos(phi),
      _sinLambda = math.sin(lambda),
      _cosLambda = math.cos(lambda);

  factory LocalFrame.at(double latitude, double longitude, double height) =>
      LocalFrame._(
        Ecef.fromGeodetic(latitude, longitude, height),
        latitude * _degree,
        longitude * _degree,
      );

  /// East, north, up offsets in metres from the observer to [target].
  (double, double, double) enu(Ecef target) {
    final dx = target.x - origin.x;
    final dy = target.y - origin.y;
    final dz = target.z - origin.z;
    final east = -_sinLambda * dx + _cosLambda * dy;
    final north =
        -_sinPhi * _cosLambda * dx - _sinPhi * _sinLambda * dy + _cosPhi * dz;
    final up =
        _cosPhi * _cosLambda * dx + _cosPhi * _sinLambda * dy + _sinPhi * dz;
    return (east, north, up);
  }

  /// Null only when the target is the observer.
  LookAngle? look(Ecef target) {
    final (east, north, up) = enu(target);
    final range = math.sqrt(east * east + north * north + up * up);
    if (!(range > 0)) return null;
    var azimuth = math.atan2(east, north) / _degree;
    if (azimuth < 0) azimuth += 360;
    final elevation =
        math.atan2(up, math.sqrt(east * east + north * north)) / _degree;
    return LookAngle(
      azimuth,
      elevation,
      range,
      Vec3(east / range, north / range, up / range),
    );
  }
}
