import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../../weather/domain/models/coarse_location.dart';
import '../data/sky_aircraft.dart';
import '../data/sky_aircraft_source.dart';
import '../domain/sky_aircraft_position.dart';

enum AircraftProblem {
  /// The feed's daily allowance for this network is used up.
  limited,

  /// The last request failed; older positions show until they age out.
  unavailable,
}

/// Longest wait after repeated failures.
const _maxBackoff = Duration(minutes: 5);

/// Polls the aircraft feed only while the layer is on, the map is in the
/// foreground and there is a cell. Anything else stops the timer and cancels a
/// request in flight, so a hidden map makes no requests.
class SkyAircraftTracker extends ChangeNotifier {
  final AircraftSource _source;
  final DateTime Function() _now;

  SkyAircraftTracker(this._source, this._now);

  bool _enabled = false, _active = false;
  CoarseLocation? _cell;
  Timer? _timer;
  CancelToken? _cancel;
  int _generation = 0, _failures = 0;
  bool _inFlight = false;
  DateTime? _waitUntil;

  AircraftSnapshot? _snapshot;
  AircraftProblem? _problem;

  /// Requests made since this tracker was created. For tests and the panel.
  int requests = 0;

  bool get polling => _timer != null;
  AircraftSnapshot? get snapshot => _snapshot;
  AircraftProblem? get problem => _problem;
  bool get enabled => _enabled;

  void update({
    required bool enabled,
    required bool active,
    required CoarseLocation? cell,
  }) {
    if (enabled == _enabled && active == _active && cell == _cell) return;
    if (cell != _cell || !enabled) {
      // Positions belong to the cell they were asked for.
      _snapshot = null;
      _problem = null;
      _failures = 0;
      // A daily limit belongs to the network, not the cell: keep _waitUntil.
    }
    _enabled = enabled;
    _active = active;
    _cell = cell;
    _stop();
    if (enabled && active && cell != null) {
      unawaited(_poll());
      _timer = Timer.periodic(aircraftRefresh, (_) => unawaited(_poll()));
    }
    notifyListeners();
  }

  /// Aircraft above the horizon now, or none while the layer is off.
  List<SkyAircraftFix> place() {
    final snapshot = _snapshot, cell = _cell;
    if (!_enabled || snapshot == null || cell == null) return const [];
    return placeAircraft(snapshot, _now().toUtc(), cell);
  }

  /// True when there was data but every position has aged past drawing.
  bool get outOfDate {
    final snapshot = _snapshot;
    if (snapshot == null) return false;
    final age = _now().toUtc().difference(snapshot.receivedAt);
    return age.isNegative || age > aircraftMaxPositionAge;
  }

  Future<void> _poll() async {
    final cell = _cell;
    if (_inFlight || cell == null) return;
    final now = _now().toUtc();
    final wait = _waitUntil;
    if (wait != null && now.isBefore(wait)) return;
    final generation = _generation;
    final cancel = _cancel = CancelToken();
    _inFlight = true;
    requests++;
    try {
      final snapshot = await _source.fetch(cell, cancel: cancel);
      if (generation != _generation) return;
      _snapshot = snapshot;
      _problem = null;
      _failures = 0;
      _waitUntil = null;
    } on AircraftRateLimited catch (e) {
      if (generation != _generation) return;
      _problem = AircraftProblem.limited;
      _waitUntil = _now().toUtc().add(e.retryAfter);
    } catch (e) {
      if (generation != _generation) return;
      if (e is DioException && e.type == DioExceptionType.cancel) return;
      _problem = AircraftProblem.unavailable;
      _failures++;
      final backoff = aircraftRefresh * (1 << math.min(_failures - 1, 6));
      _waitUntil = _now().toUtc().add(
        backoff > _maxBackoff ? _maxBackoff : backoff,
      );
    } finally {
      if (generation == _generation) {
        _inFlight = false;
        _cancel = null;
      }
    }
    notifyListeners();
  }

  void _stop() {
    _generation++;
    _timer?.cancel();
    _timer = null;
    _cancel?.cancel();
    _cancel = null;
    _inFlight = false;
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }
}
