import 'package:satellite_observer/satellite_observer.dart' as so;

import '../../weather/domain/models/coarse_location.dart';
import '../data/sky_satellites.dart';
import 'sky_attitude.dart';

/// Most satellites drawn at once, highest first.
const maxSatellitesShown = 60;

/// A satellite placed on the sky for one observer at one moment.
class SkySatelliteFix {
  final SatelliteElements satellite;
  final double azimuth, elevation, rangeKm;

  /// In sunlight, so it can shine; one in Earth's shadow is invisible.
  final bool sunlit;
  final Vec3 direction;
  const SkySatelliteFix(
    this.satellite,
    this.azimuth,
    this.elevation,
    this.rangeKm,
    this.sunlit,
    this.direction,
  );

  /// The International Space Station.
  bool get isIss => satellite.norad == '25544';
}

/// SGP4 propagators for one catalog seen from one cell. Building one runs
/// each satellite's initialisation once; [at] then costs one propagation per
/// satellite. Satellites from the 0.1° cell: at 400 km or more away, the
/// cell's few km move them by well under a degree.
class SkySatelliteSky {
  final SatelliteCatalog catalog;
  final CoarseLocation cell;
  final List<(SatelliteElements, so.SatelliteObserver)> _observers;

  SkySatelliteSky(this.catalog, this.cell) : _observers = _build(catalog, cell);

  static List<(SatelliteElements, so.SatelliteObserver)> _build(
    SatelliteCatalog catalog,
    CoarseLocation cell,
  ) {
    final site = so.Observer(
      latitudeDeg: cell.latitude,
      longitudeDeg: cell.longitude,
    );
    final out = <(SatelliteElements, so.SatelliteObserver)>[];
    for (final s in catalog.satellites) {
      try {
        out.add((
          s,
          so.SatelliteObserver(elements: s.elements, observer: site),
        ));
      } on so.SatelliteObserverException {
        continue;
      }
    }
    return out;
  }

  /// Satellites above the horizon at [utc], highest first. Element sets older
  /// than [satelliteMaxElementAge] (either way) are left out.
  List<SkySatelliteFix> at(DateTime utc) {
    final out = <SkySatelliteFix>[];
    for (final (s, observer) in _observers) {
      final age = utc.difference(observer.epoch).abs();
      if (age > satelliteMaxElementAge) continue;
      final so.LookAngle look;
      try {
        look = observer.lookAngleAt(utc);
      } on so.SatelliteObserverException {
        continue; // Decayed or otherwise unpropagatable.
      }
      if (!(look.elevationDeg >= 0)) continue;
      bool sunlit;
      try {
        sunlit = observer.isSatelliteSunlit(utc);
      } on so.SatelliteObserverException {
        sunlit = false;
      }
      out.add(
        SkySatelliteFix(
          s,
          look.azimuthDeg,
          look.elevationDeg,
          look.rangeKm,
          sunlit,
          Vec3.fromAzAlt(look.azimuthDeg, look.elevationDeg),
        ),
      );
    }
    out.sort((a, b) => b.elevation.compareTo(a.elevation));
    return out.length > maxSatellitesShown
        ? out.sublist(0, maxSatellitesShown)
        : out;
  }

  /// When [norad] next culminates above 10° within two days of [after], or
  /// null if it doesn't.
  DateTime? nextPass(String norad, DateTime after) {
    for (final (s, observer) in _observers) {
      if (s.norad != norad) continue;
      try {
        final pass = observer.nextPass(after: after);
        return pass?.culmination.utc;
      } on so.SatelliteObserverException {
        return null;
      }
    }
    return null;
  }
}
