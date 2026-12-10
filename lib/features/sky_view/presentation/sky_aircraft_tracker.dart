import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../weather/domain/models/coarse_location.dart';
import '../data/sky_aircraft.dart';
import '../data/sky_aircraft_source.dart';
import '../domain/sky_aircraft_position.dart';
import '../domain/sky_observer.dart';

enum AircraftProblem {
  /// The feed's daily allowance for this network is used up.
  limited,

  /// The last request failed; older positions show until they age out.
  unavailable,
}

/// Longest wait after repeated failures.
const _maxBackoff = Duration(minutes: 5);

/// Longest daily-limit wait honoured, also for a stored one.
const _maxLimitWait = Duration(hours: 24);

/// Keeps the daily-limit deadline beyond one visit to the map, so closing and
/// reopening Sky View cannot ask again before `Retry-After` has passed.
abstract class AircraftCooldownStore {
  Future<DateTime?> load();
  Future<void> save(DateTime? until);
}

/// Stores the deadline on the phone (milliseconds since the epoch, UTC).
class PrefsAircraftCooldownStore implements AircraftCooldownStore {
  const PrefsAircraftCooldownStore();

  static const key = 'sky_view.aircraft_limited_until_v1';

  @override
  Future<DateTime?> load() async {
    final prefs = await SharedPreferences.getInstance();
    final ms = prefs.getInt(key);
    return ms == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
  }

  @override
  Future<void> save(DateTime? until) async {
    final prefs = await SharedPreferences.getInstance();
    if (until == null) {
      await prefs.remove(key);
    } else {
      await prefs.setInt(key, until.toUtc().millisecondsSinceEpoch);
    }
  }
}

final skyAircraftCooldownStoreProvider = Provider<AircraftCooldownStore>(
  (ref) => const PrefsAircraftCooldownStore(),
);

/// Polls the aircraft feed only while the layer is on, the map is in the
/// foreground and there is a cell. Anything else stops the timer and cancels a
/// request in flight, so a hidden map makes no requests.
class SkyAircraftTracker extends ChangeNotifier {
  final AircraftSource _source;
  final DateTime Function() _now;

  SkyAircraftTracker(this._source, this._now, [this._cooldown]) {
    _restored = _restore();
  }

  final AircraftCooldownStore? _cooldown;
  late final Future<void> _restored;

  bool _enabled = false, _active = false;
  CoarseLocation? _cell;
  Timer? _timer;
  CancelToken? _cancel;
  int _generation = 0, _failures = 0;
  bool _inFlight = false;
  DateTime? _waitUntil;

  /// Daily-limit deadline; kept across cells, visits and restarts.
  DateTime? _limitedUntil;

  AircraftSnapshot? _snapshot;
  AircraftProblem? _problem;

  /// Requests made since this tracker was created. For tests and the panel.
  int requests = 0;

  bool get polling => _timer != null;
  AircraftSnapshot? get snapshot => _snapshot;
  AircraftProblem? get problem => _problem;
  bool get enabled => _enabled;

  /// The phone's precise fix, used only to place planes on this phone. The
  /// feed is always asked with the cell (see [_poll]): this never reaches it.
  PreciseObserver? _precise;

  /// Sets or clears the precise fix. Null means approximate directions.
  set precise(PreciseObserver? value) {
    if (identical(value, _precise)) return;
    _precise = value;
    notifyListeners();
  }

  /// True when planes are placed from the phone's precise fix rather than
  /// the cell centre.
  bool get usesPrecise {
    final precise = _precise, cell = _cell;
    return _enabled && precise != null && cell != null && precise.isIn(cell);
  }

  void update({
    required bool enabled,
    required bool active,
    required CoarseLocation? cell,
  }) {
    if (enabled == _enabled && active == _active && cell == _cell) return;
    // The precise fix lives only while the layer is on and showing.
    if (!enabled || !active) _precise = null;
    if (cell != _cell || !enabled) {
      // Positions belong to the cell they were asked for.
      _snapshot = null;
      _problem = null;
      _failures = 0;
      // A daily limit belongs to the network, not the cell: keep
      // _limitedUntil.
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
    return placeAircraft(snapshot, _now().toUtc(), cell, precise: _precise);
  }

  /// True when there was data but every position has aged past drawing.
  bool get outOfDate {
    final snapshot = _snapshot;
    if (snapshot == null) return false;
    final age = _now().toUtc().difference(snapshot.receivedAt);
    return age.isNegative || age > aircraftMaxPositionAge;
  }

  Future<void> _restore() async {
    try {
      final until = await _cooldown?.load();
      if (until == null) return;
      // A clock set back, or a bad value, never waits longer than a day.
      final latest = _now().toUtc().add(_maxLimitWait);
      final restored = until.isAfter(latest) ? latest : until;
      final current = _limitedUntil;
      if (current == null || restored.isAfter(current)) {
        _limitedUntil = restored;
      }
    } catch (_) {
      // No store: the limit lasts for this visit only.
    }
  }

  void _persistLimit(DateTime? until) {
    final store = _cooldown;
    if (store == null) return;
    unawaited(store.save(until).catchError((Object _) {}));
  }

  Future<void> _poll() async {
    final generation = _generation;
    // Nothing goes out before a stored daily limit has been read.
    await _restored;
    if (generation != _generation) return;
    final cell = _cell;
    if (_inFlight || cell == null) return;
    final now = _now().toUtc();
    final limited = _limitedUntil;
    if (limited != null && now.isBefore(limited)) {
      if (_problem != AircraftProblem.limited) {
        _problem = AircraftProblem.limited;
        notifyListeners();
      }
      return;
    }
    final wait = _waitUntil;
    if (wait != null && now.isBefore(wait)) return;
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
      if (_limitedUntil != null) {
        _limitedUntil = null;
        _persistLimit(null);
      }
    } on AircraftRateLimited catch (e) {
      if (generation != _generation) return;
      _problem = AircraftProblem.limited;
      final until = _now().toUtc().add(
        e.retryAfter > _maxLimitWait ? _maxLimitWait : e.retryAfter,
      );
      _limitedUntil = until;
      _persistLimit(until);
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
    _precise = null;
    super.dispose();
  }
}
