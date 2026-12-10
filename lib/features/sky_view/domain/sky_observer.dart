import '../../weather/domain/models/coarse_location.dart';

/// The phone's own position, for aircraft directions on this phone only.
///
/// Owner ruling 2026-12-10: the aircraft layer may place planes from the
/// precise fix, but the fix is never sent, stored, logged or put in a crash
/// report. The feed request keeps using the 0.1° [CoarseLocation]; nothing in
/// the request path takes this type. It lives in memory while the map is
/// open and the layer is on, and [toString] never prints the coordinates.
class PreciseObserver {
  /// Geodetic latitude and longitude in degrees (east positive).
  final double latitude, longitude;

  /// Metres above the WGS84 ellipsoid (0 when the phone gives no usable
  /// height).
  final double height;

  const PreciseObserver(this.latitude, this.longitude, {this.height = 0});

  /// True when this fix lies inside [cell]. A location typed by hand, or a
  /// fix from a different cell, is not this observer: the cell wins.
  bool isIn(CoarseLocation cell) =>
      CoarseLocation.round(latitude, longitude) == cell;

  @override
  String toString() => 'PreciseObserver(<on device only>)';
}
