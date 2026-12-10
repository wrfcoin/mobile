import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../data/sky_catalog.dart';
import '../data/sky_star_catalog.dart';
import '../domain/sky_aircraft_position.dart';
import '../domain/sky_attitude.dart';
import '../domain/sky_frame.dart';
import '../domain/sky_moon.dart';
import '../domain/sky_projection.dart';
import '../domain/sky_satellite_position.dart';
import 'sky_star_layer.dart';

const skyBackground = Color(0xFF050B18);
const _ground = Color(0xFF17140F);
const _gridColor = Color(0x2E9FB7D9);
const _horizonColor = Color(0xFF7FB2A0);
const _reticleColor = Color(0xCCFFFFFF);
const _alignColor = Color(0xFFFFC857);
const _constellationColor = Color(0xB38FB4E0);
const aircraftColor = Color(0xFF5CE1E6);
const satelliteColor = Color(0xFFFFC46B);

const _planetColors = <String, Color>{
  'Mercury': Color(0xFFCFC6B8),
  'Venus': Color(0xFFFFF4D6),
  'Mars': Color(0xFFFF8A65),
  'Jupiter': Color(0xFFFFE0B2),
  'Saturn': Color(0xFFE6D08A),
  'Uranus': Color(0xFFA7E3E6),
  'Neptune': Color(0xFF8FB4FF),
};

/// Altitude circles and azimuth lines, computed once.
final List<List<Vec3>> _gridLines = [
  for (var alt = 15; alt <= 75; alt += 15)
    [
      for (var az = 0; az <= 360; az += 6)
        Vec3.fromAzAlt(az.toDouble(), alt.toDouble()),
    ],
  for (var az = 0; az < 360; az += 30)
    [
      for (var alt = -75; alt <= 75; alt += 5)
        Vec3.fromAzAlt(az.toDouble(), alt.toDouble()),
    ],
];

const _compassPoints = <(String, double)>[
  ('N', 0),
  ('NE', 45),
  ('E', 90),
  ('SE', 135),
  ('S', 180),
  ('SW', 225),
  ('W', 270),
  ('NW', 315),
];

/// Drawing size in pixels. Stars by catalog magnitude; solar system bodies by a
/// fixed symbol size, because the catalog holds no magnitude for them and the
/// app does not invent one.
double skyObjectRadius(SkyFix fix) {
  if (fix.object.id == 'Sun') return 9;
  if (fix.object.id == moonId) return 8;
  if (fix.isSolarSystem) {
    return const {'Uranus', 'Neptune'}.contains(fix.object.id) ? 2.2 : 4;
  }
  return skyStarRadius(fix.object.magnitude);
}

/// The nearest above-map object to a tap, within reach of a fingertip.
SkyFix? skyObjectAt(
  Offset tap,
  List<SkyFix> fixes,
  SkyPose pose,
  Size size, {
  double reach = 32,
}) {
  final projection = SkyProjection(pose, size);
  SkyFix? best;
  var bestDistance = reach;
  for (final fix in fixes) {
    final at = projection.project(fix.direction);
    if (at == null) continue;
    final distance = (at - tap).distance;
    if (distance < bestDistance) {
      bestDistance = distance;
      best = fix;
    }
  }
  return best;
}

/// The nearest drawn aircraft to a tap, within reach of a fingertip.
SkyAircraftFix? skyAircraftAt(
  Offset tap,
  List<SkyAircraftFix> aircraft,
  SkyPose pose,
  Size size, {
  double reach = 24,
}) {
  final projection = SkyProjection(pose, size);
  SkyAircraftFix? best;
  var bestDistance = reach;
  for (final fix in aircraft) {
    final at = projection.project(fix.look.direction);
    if (at == null) continue;
    final distance = (at - tap).distance;
    if (distance < bestDistance) {
      bestDistance = distance;
      best = fix;
    }
  }
  return best;
}

/// Where a constellation name sits on screen, or null if it is not shown there.
Rect? _constellationLabelBox(
  SkyConstellationLabel label,
  SkyProjection projection,
  SkyFrame frame,
  SkyLabelCache labels,
) {
  final direction = frame.toHorizontal3(label.x, label.y, label.z);
  if (direction.z < 0) return null;
  final at = projection.project(direction);
  if (at == null) return null;
  final text = labels.get(label.text, _constellationColor);
  return Rect.fromLTWH(
    at.dx - text.width / 2,
    at.dy - text.height / 2,
    text.width,
    text.height,
  );
}

/// The constellation whose name is under a tap.
SkyConstellation? skyConstellationAt(
  Offset tap,
  SkyStarCatalog catalog,
  SkyProjection projection,
  SkyFrame frame,
  SkyLabelCache labels,
) {
  for (final label in catalog.labels) {
    final box = _constellationLabelBox(label, projection, frame, labels);
    if (box != null && box.inflate(6).contains(tap)) {
      return label.constellation;
    }
  }
  return null;
}

/// Layout-only label cache, so a redraw does not re-shape text.
class SkyLabelCache {
  final _painters = <String, TextPainter>{};

  /// The app theme's font, set from the screen.
  String? fontFamily;
  TextPainter get(String text, Color color, {double size = 11}) =>
      _painters.putIfAbsent('$text/${color.toARGB32()}/$size', () {
        return TextPainter(
          text: TextSpan(
            text: text,
            style: TextStyle(
              color: color,
              fontSize: size,
              fontFamily: fontFamily,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
      });
  void dispose() {
    for (final painter in _painters.values) {
      painter.dispose();
    }
    _painters.clear();
  }
}

class SkyMapPainter extends CustomPainter {
  final ValueListenable<SkyPose?> pose;
  final List<SkyFix> fixes;
  final bool aligning;
  final SkyLabelCache labels;

  /// The naked-eye stars and figures, once the catalog has loaded. Without
  /// them the map still shows [fixes].
  final SkyStarLayer? stars;

  /// Null until there is a location, and so a sky to place.
  final SkyFrame? frame;
  final bool constellations;

  /// Live aircraft, empty while the layer is off.
  final List<SkyAircraftFix> aircraft;

  /// Satellites above the horizon, empty while the layer is off.
  final List<SkySatelliteFix> satellites;

  SkyMapPainter({
    required this.pose,
    required this.fixes,
    required this.aligning,
    required this.labels,
    this.stars,
    this.frame,
    this.constellations = true,
    this.aircraft = const [],
    this.satellites = const [],
  }) : super(repaint: pose);

  static final _gridPaint = Paint()
    ..color = _gridColor
    ..style = PaintingStyle.stroke
    ..strokeWidth = 0.7;
  static final _horizonPaint = Paint()
    ..color = _horizonColor
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.4;
  static final _groundPaint = Paint()..color = _ground;
  static final _starPaint = Paint()..color = const Color(0xFFEAF2FF);
  static final _dimPaint = Paint()..color = const Color(0x55EAF2FF);
  static final _outlinePaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = skyBackground);
    final current = pose.value;
    if (current == null) return;
    canvas.clipRect(Offset.zero & size);
    final projection = SkyProjection(current, size);
    _paintGround(canvas, size, projection);
    _paintGrid(canvas, size, projection);
    _paintCompass(canvas, size, projection);
    // Fixes empty means the location or the date is gone: draw no sky at all.
    final layer = stars, placedFrame = fixes.isEmpty ? null : frame;
    if (layer != null && placedFrame != null) {
      layer.paint(
        canvas,
        projection,
        placedFrame,
        constellations: constellations,
      );
    }
    final placed = _paintObjects(canvas, size, projection);
    _paintSatellites(canvas, size, projection, placed);
    _paintAircraft(canvas, size, projection, placed);
    if (layer != null && placedFrame != null && constellations) {
      _paintConstellationNames(canvas, size, projection, placedFrame, placed);
    }
    _paintReticle(canvas, size);
  }

  void _paintGround(Canvas canvas, Size size, SkyProjection projection) {
    final horizon = projection.horizon;
    final screen = Offset.zero & size;
    final radius = horizon.radius;
    if (radius != null) {
      final circle = Rect.fromCircle(center: horizon.point, radius: radius);
      final path = Path()..addOval(circle);
      if (horizon.groundOutside) {
        path
          ..addRect(screen)
          ..fillType = PathFillType.evenOdd;
      }
      canvas.drawPath(path, _groundPaint);
      canvas.drawCircle(horizon.point, radius, _horizonPaint);
      return;
    }
    final zenithward = horizon.zenithward!;
    final along = Offset(-zenithward.dy, zenithward.dx);
    final reach = size.longestSide * 2;
    final a = horizon.point + along * reach, b = horizon.point - along * reach;
    final away = zenithward * -reach;
    canvas.drawPath(
      Path()
        ..moveTo(a.dx, a.dy)
        ..lineTo(b.dx, b.dy)
        ..lineTo(b.dx + away.dx, b.dy + away.dy)
        ..lineTo(a.dx + away.dx, a.dy + away.dy)
        ..close(),
      _groundPaint,
    );
    canvas.drawLine(a, b, _horizonPaint);
  }

  void _paintGrid(Canvas canvas, Size size, SkyProjection projection) {
    final path = Path();
    final limit = size.longestSide * 3;
    for (final line in _gridLines) {
      Offset? previous;
      for (final point in line) {
        final at = projection.project(point);
        // Drop a segment that wraps behind the viewer rather than drawing it
        // straight across the screen.
        final usable = at != null && at.distance < limit;
        if (usable) {
          if (previous == null) {
            path.moveTo(at.dx, at.dy);
          } else {
            path.lineTo(at.dx, at.dy);
          }
        }
        previous = usable ? at : null;
      }
    }
    canvas.drawPath(path, _gridPaint);
  }

  void _paintCompass(Canvas canvas, Size size, SkyProjection projection) {
    for (final (name, azimuth) in _compassPoints) {
      final at = projection.project(Vec3.fromAzAlt(azimuth, 0));
      if (at == null || !(Offset.zero & size).contains(at)) continue;
      final text = labels.get(name, _horizonColor, size: 13);
      text.paint(canvas, at + Offset(-text.width / 2, 3));
    }
  }

  /// After the star names, so a crowded patch gives up the constellation's.
  void _paintConstellationNames(
    Canvas canvas,
    Size size,
    SkyProjection projection,
    SkyFrame frame,
    List<Rect> placed,
  ) {
    final screen = Offset.zero & size;
    for (final label in stars!.catalog.labels) {
      final box = _constellationLabelBox(label, projection, frame, labels);
      if (box == null || !screen.overlaps(box) || placed.any(box.overlaps)) {
        continue;
      }
      placed.add(box);
      labels.get(label.text, _constellationColor).paint(canvas, box.topLeft);
    }
  }

  /// Returns the screen boxes it took, for later labels to avoid.
  List<Rect> _paintObjects(Canvas canvas, Size size, SkyProjection projection) {
    final screen = (Offset.zero & size).inflate(12);
    final placed = <Rect>[
      Rect.fromCircle(center: size.center(Offset.zero), radius: 16),
    ];
    final visible = <(SkyFix, Offset)>[];
    for (final fix in fixes) {
      final at = projection.project(fix.direction);
      if (at == null || !screen.contains(at)) continue;
      visible.add((fix, at));
      final radius = skyObjectRadius(fix);
      final below = fix.horizontal.altitude < 0;
      if (fix.isSolarSystem) {
        final color = switch (fix.object.id) {
          'Sun' => const Color(0xFFFFD54F),
          moonId => const Color(0xFFE8E8E0),
          final id => _planetColors[id] ?? Colors.white,
        };
        final fill = Paint()
          ..color = below ? color.withValues(alpha: 0.35) : color;
        canvas.drawCircle(at, radius, fill);
        canvas.drawCircle(
          at,
          radius + 2.5,
          _outlinePaint..color = color.withValues(alpha: below ? 0.2 : 0.55),
        );
      } else {
        canvas.drawCircle(at, radius, below ? _dimPaint : _starPaint);
      }
    }
    // Labels last, solar system and brightest first, so a crowded patch keeps
    // the names people look for.
    visible.sort((a, b) => _labelRank(a.$1).compareTo(_labelRank(b.$1)));
    for (final (fix, at) in visible) {
      if (fix.horizontal.altitude < 0) continue;
      final color = fix.isSolarSystem
          ? (_planetColors[fix.object.id] ?? const Color(0xFFFFF3C4))
          : const Color(0xFFB9C7DE);
      final text = labels.get(fix.object.name, color);
      final radius = skyObjectRadius(fix) + 4;
      final box = Rect.fromLTWH(
        at.dx + radius,
        at.dy - text.height / 2,
        text.width,
        text.height,
      );
      if (placed.any(box.overlaps)) continue;
      placed.add(box);
      text.paint(canvas, box.topLeft);
    }
    return placed;
  }

  /// A small square per satellite: bright when sunlit, faint in Earth's
  /// shadow, where it cannot be seen. Names for sunlit ones where there is room,
  /// the space station first.
  void _paintSatellites(
    Canvas canvas,
    Size size,
    SkyProjection projection,
    List<Rect> placed,
  ) {
    if (satellites.isEmpty) return;
    final screen = (Offset.zero & size).inflate(12);
    final shown = <(SkySatelliteFix, Offset)>[];
    for (final fix in satellites) {
      final at = projection.project(fix.direction);
      if (at == null || !screen.contains(at)) continue;
      final color = fix.sunlit
          ? satelliteColor
          : satelliteColor.withValues(alpha: 0.3);
      final half = fix.isIss ? 4.0 : 2.5;
      canvas.drawRect(
        Rect.fromCenter(center: at, width: half * 2, height: half * 2),
        Paint()..color = color,
      );
      if (fix.sunlit) shown.add((fix, at));
    }
    shown.sort((a, b) => (a.$1.isIss ? 0 : 1).compareTo(b.$1.isIss ? 0 : 1));
    for (final (fix, at) in shown) {
      final text = labels.get(skySatelliteLabel(fix), satelliteColor, size: 10);
      final left = at.dx + 7 + text.width > size.width
          ? at.dx - 7 - text.width
          : at.dx + 7;
      final box = Rect.fromLTWH(
        left,
        at.dy - text.height / 2,
        text.width,
        text.height,
      );
      if (placed.any(box.overlaps)) continue;
      placed.add(box);
      text.paint(canvas, box.topLeft);
    }
  }

  /// A small arrowhead along each plane's track, with its callsign and height.
  /// Drawn after the solar system and named stars, so a busy airport does not
  /// hide the Moon's name.
  void _paintAircraft(
    Canvas canvas,
    Size size,
    SkyProjection projection,
    List<Rect> placed,
  ) {
    if (aircraft.isEmpty) return;
    final screen = (Offset.zero & size).inflate(12);
    for (final fix in aircraft) {
      final at = projection.project(fix.look.direction);
      if (at == null || !screen.contains(at)) continue;
      final color = fix.stale
          ? aircraftColor.withValues(alpha: 0.45)
          : aircraftColor;
      canvas.drawPath(
        _aircraftGlyph(fix, projection, at),
        Paint()..color = color,
      );
      final text = labels.get(skyAircraftLabel(fix), color, size: 10);
      // Right of the plane, or left of it near the right edge.
      final left = at.dx + 9 + text.width > size.width
          ? at.dx - 9 - text.width
          : at.dx + 9;
      final box = Rect.fromLTWH(
        left,
        at.dy - text.height / 2,
        text.width,
        text.height,
      );
      if (placed.any(box.overlaps)) continue;
      placed.add(box);
      text.paint(canvas, box.topLeft);
    }
  }

  /// Pointing the way the plane flies as seen on screen: where it would be
  /// after a short hop along its track, projected. Without a track, a diamond.
  Path _aircraftGlyph(SkyAircraftFix fix, SkyProjection projection, Offset at) {
    final track = fix.report.track;
    var forward = const Offset(0, -1);
    if (track != null) {
      final ahead = projection.project(skyAircraftAhead(fix));
      final step = ahead == null ? null : ahead - at;
      if (step != null && step.distance > 0.01) {
        forward = step / step.distance;
      }
    }
    final side = Offset(-forward.dy, forward.dx);
    if (track == null) {
      return Path()
        ..moveTo(at.dx + forward.dx * 6, at.dy + forward.dy * 6)
        ..lineTo(at.dx + side.dx * 4, at.dy + side.dy * 4)
        ..lineTo(at.dx - forward.dx * 6, at.dy - forward.dy * 6)
        ..lineTo(at.dx - side.dx * 4, at.dy - side.dy * 4)
        ..close();
    }
    final nose = at + forward * 8;
    final tail = at - forward * 5;
    return Path()
      ..moveTo(nose.dx, nose.dy)
      ..lineTo(tail.dx + side.dx * 5, tail.dy + side.dy * 5)
      ..lineTo(at.dx - forward.dx * 2, at.dy - forward.dy * 2)
      ..lineTo(tail.dx - side.dx * 5, tail.dy - side.dy * 5)
      ..close();
  }

  double _labelRank(SkyFix fix) =>
      fix.isSolarSystem ? -10 : fix.object.magnitude;

  void _paintReticle(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final paint = Paint()
      ..color = aligning ? _alignColor : _reticleColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = aligning ? 2 : 1.2;
    canvas.drawCircle(center, 14, paint);
    for (final direction in const [
      Offset(1, 0),
      Offset(-1, 0),
      Offset(0, 1),
      Offset(0, -1),
    ]) {
      canvas.drawLine(center + direction * 14, center + direction * 22, paint);
    }
  }

  @override
  bool shouldRepaint(SkyMapPainter old) =>
      !identical(old.fixes, fixes) ||
      old.aligning != aligning ||
      !identical(old.stars, stars) ||
      !identical(old.frame, frame) ||
      old.constellations != constellations ||
      !identical(old.aircraft, aircraft) ||
      !identical(old.satellites, satellites) ||
      !identical(old.pose, pose);
}

/// The direction to a plane after a short hop along its track, level, in the
/// observer's east/north/up. Over the few tens of km a plane is visible, the
/// plane's own east/north is the observer's to well under a degree.
Vec3 skyAircraftAhead(SkyAircraftFix fix, {double metres = 500}) {
  final track = (fix.report.track ?? 0) * math.pi / 180;
  final d = fix.look.direction.scaled(fix.look.range);
  return Vec3(
    d.x + math.sin(track) * metres,
    d.y + math.cos(track) * metres,
    d.z,
  ).unit;
}

/// "TEST101 35,575 ft", or the hex address when there is no callsign.
String skyAircraftLabel(SkyAircraftFix fix) {
  final r = fix.report;
  final feet = (r.altitudeFeet / 100).round() * 100;
  final digits = feet.abs().toString();
  final grouped = StringBuffer();
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) grouped.write(',');
    grouped.write(digits[i]);
  }
  return '${r.callsign ?? r.hex.toUpperCase()} ${feet < 0 ? '-' : ''}$grouped ft';
}

/// "ISS" for the space station, otherwise CelesTrak's name.
String skySatelliteLabel(SkySatelliteFix fix) =>
    fix.isIss ? 'ISS' : fix.satellite.name;

/// The nearest drawn satellite to a tap.
SkySatelliteFix? skySatelliteAt(
  Offset tap,
  List<SkySatelliteFix> satellites,
  SkyPose pose,
  Size size, {
  double reach = 20,
}) {
  final projection = SkyProjection(pose, size);
  SkySatelliteFix? best;
  var bestDistance = reach;
  for (final fix in satellites) {
    final at = projection.project(fix.direction);
    if (at == null) continue;
    final distance = (at - tap).distance;
    if (distance < bestDistance) {
      bestDistance = distance;
      best = fix;
    }
  }
  return best;
}
