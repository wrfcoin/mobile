import '../../weather/domain/models/coarse_location.dart';
import '../data/sky_aircraft.dart';
import 'sky_geodesy.dart';
import 'sky_observer.dart';

/// Most aircraft drawn at once, nearest first. Keeps a busy hub readable.
const maxAircraftShown = 40;

/// An aircraft placed on the sky for one observer at one moment.
class SkyAircraftFix {
  final AircraftReport report;
  final LookAngle look;

  /// True once the report is older than [aircraftMaxExtrapolation], so the
  /// map draws it where it was rather than where it probably is.
  final bool stale;
  const SkyAircraftFix(this.report, this.look, {required this.stale});
}

/// Places a snapshot's aircraft for one observer. Only aircraft above the
/// horizon are returned, nearest first.
///
/// With a [precise] fix inside [cell], the observer is the phone itself. Without
/// one (or with a fix from another cell, as when the location was typed by
/// hand) it is the centre of [cell] on the ellipsoid: up to ~8 km out, which
/// moves a plane 10 km away by many degrees. The screen says which.
List<SkyAircraftFix> placeAircraft(
  AircraftSnapshot snapshot,
  DateTime now,
  CoarseLocation cell, {
  PreciseObserver? precise,
}) {
  final since = now.difference(snapshot.receivedAt);
  if (since.isNegative) return const [];
  final frame = precise != null && precise.isIn(cell)
      ? LocalFrame.at(precise.latitude, precise.longitude, precise.height)
      : LocalFrame.at(cell.latitude, cell.longitude, 0);
  final out = <SkyAircraftFix>[];
  for (final report in snapshot.aircraft) {
    final at = report.positionAfter(since);
    if (at == null) continue;
    final look = frame.look(Ecef.fromGeodetic(at.$1, at.$2, report.altitude));
    if (look == null || look.elevation < 0) continue;
    out.add(
      SkyAircraftFix(
        report,
        look,
        stale: report.positionAge + since > aircraftMaxExtrapolation,
      ),
    );
  }
  out.sort((a, b) => a.look.range.compareTo(b.look.range));
  return out.length > maxAircraftShown ? out.sublist(0, maxAircraftShown) : out;
}
