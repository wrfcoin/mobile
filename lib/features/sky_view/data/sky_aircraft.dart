import 'dart:math' as math;

import '../domain/sky_geodesy.dart';

/// A position older than this when it arrives is not drawn at all.
const aircraftMaxPositionAge = Duration(seconds: 60);

/// A position is moved along its track for at most this long. Past that a plane
/// is drawn where it was last heard, and is dropped at [aircraftMaxPositionAge].
const aircraftMaxExtrapolation = Duration(seconds: 30);

const _knot = 1852 / 3600; // Metres per second.
const _earthRadius =
    6371008.8; // Mean radius, metres: plenty for 30 s of travel.

/// One aircraft position from an ADS-B feed. Only fields the map uses are kept:
/// no registration, owner or type.
class AircraftReport {
  /// ICAO 24-bit address in hex: an identifier for de-duplication and taps.
  final String hex;

  /// The flight's callsign, trimmed, or null when the feed has none.
  final String? callsign;
  final double latitude, longitude;

  /// Metres. Geometric (GNSS, WGS84 ellipsoid) when [geometric], otherwise
  /// barometric pressure altitude, which can differ by a few hundred metres.
  final double altitude;
  final bool geometric;

  /// Degrees true, and knots over the ground. Null when not reported.
  final double? track, groundSpeed;

  /// How old the position already was when the feed answered.
  final Duration positionAge;

  const AircraftReport({
    required this.hex,
    required this.callsign,
    required this.latitude,
    required this.longitude,
    required this.altitude,
    required this.geometric,
    required this.track,
    required this.groundSpeed,
    required this.positionAge,
  });

  double get altitudeFeet => altitude / metresPerFoot;

  /// Where the plane probably is [sinceFetch] after the feed answered: moved
  /// along its track at its ground speed, for at most
  /// [aircraftMaxExtrapolation]. Null once the position is too old to draw.
  (double, double)? positionAfter(Duration sinceFetch) {
    if (sinceFetch.isNegative) return null;
    final age = positionAge + sinceFetch;
    if (age > aircraftMaxPositionAge) return null;
    final speed = groundSpeed, heading = track;
    if (speed == null || heading == null) return (latitude, longitude);
    final seconds =
        math.min(age.inMilliseconds, aircraftMaxExtrapolation.inMilliseconds) /
        1000;
    final distance = speed * _knot * seconds;
    final bearing = heading * math.pi / 180;
    final lat =
        latitude + distance * math.cos(bearing) / _earthRadius * 180 / math.pi;
    final cosLat = math.cos(latitude * math.pi / 180);
    var lon = longitude;
    if (cosLat.abs() > 1e-6) {
      lon +=
          distance *
          math.sin(bearing) /
          (_earthRadius * cosLat) *
          180 /
          math.pi;
    }
    if (lon > 180) lon -= 360;
    if (lon < -180) lon += 360;
    if (lat.abs() > 90) return (latitude, longitude);
    return (lat, lon);
  }
}

/// One answer from the feed, stamped with the phone's clock when it arrived.
class AircraftSnapshot {
  final DateTime receivedAt;
  final List<AircraftReport> aircraft;
  const AircraftSnapshot(this.receivedAt, this.aircraft);
}

double? _number(Object? value) {
  if (value is num) {
    final d = value.toDouble();
    return d.isFinite ? d : null;
  }
  return null;
}

/// Parses the readsb "v2" JSON that adsb.lol serves (`{"ac": [...]}`).
/// Anything malformed, on the ground, without a position or with a position
/// older than [aircraftMaxPositionAge] is left out, never guessed.
List<AircraftReport> parseReadsbAircraft(Object? body) {
  if (body is! Map) return const [];
  final list = body['ac'];
  if (list is! List) return const [];
  final out = <AircraftReport>[];
  final seen = <String>{};
  for (final entry in list) {
    if (entry is! Map) continue;
    final hex = entry['hex'];
    if (hex is! String || hex.isEmpty || !seen.add(hex.toLowerCase())) {
      continue;
    }
    final lat = _number(entry['lat']), lon = _number(entry['lon']);
    if (lat == null || lon == null || lat.abs() > 90 || lon.abs() > 180) {
      continue;
    }
    // alt_baro is the string "ground" for a plane on the ground, which is
    // not a number, so such a plane has no altitude and is skipped.
    final baro = entry['alt_baro'];
    final geom = _number(entry['alt_geom']);
    final feet = geom ?? _number(baro);
    if (feet == null || feet < -2000 || feet > 70000) continue;
    final seenPos = _number(entry['seen_pos']) ?? _number(entry['seen']);
    if (seenPos == null || seenPos < 0) continue;
    final age = Duration(milliseconds: (seenPos * 1000).round());
    if (age > aircraftMaxPositionAge) continue;
    final flight = entry['flight'];
    final callsign = flight is String && flight.trim().isNotEmpty
        ? flight.trim()
        : null;
    final track = _number(entry['track']);
    final gs = _number(entry['gs']);
    out.add(
      AircraftReport(
        hex: hex.toLowerCase(),
        callsign: callsign,
        latitude: lat,
        longitude: lon,
        altitude: feet * metresPerFoot,
        geometric: geom != null,
        track: track != null && track >= 0 && track <= 360 ? track : null,
        groundSpeed: gs != null && gs >= 0 && gs < 2000 ? gs : null,
        positionAge: age,
      ),
    );
  }
  return out;
}
