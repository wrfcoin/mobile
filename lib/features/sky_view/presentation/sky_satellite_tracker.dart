import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../../weather/domain/models/coarse_location.dart';
import '../data/sky_satellites.dart';
import '../domain/sky_satellite_position.dart';

/// While the layer is showing, how often to check whether the orbits are due
/// a refresh. The check itself is local; a download happens only every 2 h.
const _recheck = Duration(minutes: 10);

/// Loads orbits only while the layer is on and the map is in the foreground,
/// and places satellites for the current cell.
class SkySatelliteTracker extends ChangeNotifier {
  final SatelliteCatalogLoader _loader;
  final DateTime Function() _now;

  SkySatelliteTracker(SatelliteSource source, this._now)
    : _loader = SatelliteCatalogLoader(source);

  bool _enabled = false, _active = false, _loading = false;
  CoarseLocation? _cell;
  Timer? _timer;
  CancelToken? _cancel;
  int _generation = 0;

  SatelliteCatalog? _catalog;
  SkySatelliteSky? _sky;
  SatelliteProblem? _problem;

  int get requests => _loader.requests;
  bool get polling => _timer != null;
  SatelliteCatalog? get catalog => _catalog;
  SatelliteProblem? get problem => _problem;
  bool get loading => _loading;

  void update({
    required bool enabled,
    required bool active,
    required CoarseLocation? cell,
  }) {
    if (enabled == _enabled && active == _active && cell == _cell) return;
    final cellChanged = cell != _cell;
    _enabled = enabled;
    _active = active;
    _cell = cell;
    _stop();
    if (!enabled) {
      _sky = null;
      _problem = null;
    } else if (cellChanged) {
      _rebuild();
    }
    if (enabled && active) {
      unawaited(_refresh());
      _timer = Timer.periodic(_recheck, (_) => unawaited(_refresh()));
    }
    notifyListeners();
  }

  /// Satellites above the horizon now, or none while the layer is off.
  List<SkySatelliteFix> place() {
    final sky = _sky;
    if (!_enabled || sky == null) return const [];
    return sky.at(_now().toUtc());
  }

  /// The next pass above 10° within two days, for the details dialog.
  DateTime? nextPass(String norad) => _sky?.nextPass(norad, _now().toUtc());

  Future<void> _refresh() async {
    if (_loading) return;
    final generation = _generation;
    final cancel = _cancel = CancelToken();
    _loading = true;
    try {
      final (catalog, problem) = await _loader.load(
        _now().toUtc(),
        cancel: cancel,
      );
      if (generation != _generation) return;
      _problem = problem;
      if (catalog != null && !identical(catalog, _catalog)) {
        if (catalog.fetchedAt != _catalog?.fetchedAt || _sky == null) {
          _catalog = catalog;
          _rebuild();
        }
      }
    } catch (_) {
      if (generation != _generation) return;
      _problem = SatelliteProblem.unavailable;
    } finally {
      if (generation == _generation) {
        _loading = false;
        _cancel = null;
      }
    }
    notifyListeners();
  }

  void _rebuild() {
    final catalog = _catalog, cell = _cell;
    _sky = catalog == null || cell == null
        ? null
        : SkySatelliteSky(catalog, cell);
  }

  void _stop() {
    _generation++;
    _timer?.cancel();
    _timer = null;
    _cancel?.cancel();
    _cancel = null;
    _loading = false;
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }
}
