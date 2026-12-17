import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../weather/data/weather_location_resolver.dart';
import '../../weather/domain/models/coarse_location.dart';
import '../data/bright_stars.dart';
import '../data/catalog_license.dart';
import '../data/sky_aircraft_source.dart';
import '../data/sky_satellites.dart';
import '../data/sky_catalog.dart';
import '../data/sky_precise_location.dart';
import '../data/sky_sensors.dart';
import '../data/sky_star_catalog.dart';
import '../domain/sky_accuracy.dart';
import '../domain/sky_aircraft_position.dart';
import '../domain/sky_astronomy.dart';
import '../domain/sky_attitude.dart';
import '../domain/sky_frame.dart';
import '../domain/sky_horizon.dart';
import '../domain/sky_moon.dart';
import '../domain/sky_projection.dart';
import '../domain/sky_satellite_position.dart';
import '../domain/wmm.dart';
import 'sky_aircraft_tracker.dart';
import 'sky_map_painter.dart';
import 'sky_satellite_tracker.dart';
import 'sky_star_layer.dart';

const _alignAzimuthKey = 'sky_view.align_azimuth';
const _alignAltitudeKey = 'sky_view.align_altitude';
const _declinationKey = 'sky_view.declination_override';
const _constellationsKey = 'sky_view.constellations';
const _aircraftKey = 'sky_view.aircraft';
const _aircraftNoticeKey = 'sky_view.aircraft_notice_v1';

/// Shown once, before the first aircraft request, and in "About this map".
const aircraftPrivacyNotice =
    'Live aircraft come from adsb.lol, a free public flight-tracking '
    'service. While this layer is on and the map is open, the phone asks '
    'adsb.lol every 15 seconds for planes within 40 nautical miles of your '
    'rough location (rounded to 0.1°, about 11 km). adsb.lol sees that rounded '
    'location and your network address, as any website would. Your exact '
    'position is never sent. If you allow precise location, the phone uses it '
    'only to point at planes; it is not sent or saved. Nothing is sent to '
    'WRFCoin. Turn the layer off to stop all requests.';

/// Under the aircraft status when planes are placed from the rough cell.
const aircraftApproximateNote =
    'Approximate directions: without precise location, planes are placed '
    'from your rough area, so a nearby one can be tens of degrees off.';

const _satellitesKey = 'sky_view.satellites';
const _satelliteNoticeKey = 'sky_view.satellite_notice_v1';

/// Shown once, before the first orbit download, and in "About this map".
const satellitePrivacyNotice =
    'Satellites are worked out on this phone from orbit data published by '
    'CelesTrak, a free public service. While this layer is on, the phone '
    'downloads the orbits of about 170 bright satellites and space stations, '
    'at most once every 2 hours. The download names no location. CelesTrak '
    'sees your network address, as any website would. Nothing is sent to '
    'WRFCoin. Turn the layer off to stop all downloads.';

/// ODbL 1.0 asks for attribution wherever the data is shown.
const aircraftAttribution =
    'Aircraft data: adsb.lol, available under the Open Database License (ODbL) 1.0.';

/// A sensor silent for longer than this no longer describes where the phone is.
const _staleAfter = Duration(seconds: 4);

/// How long to wait for a first rotation-vector reading before using the
/// fallback. Covers a sensor that is listed but never reports.
const _firstSampleWait = Duration(seconds: 2);

/// Time constants for the attitude filter: the fused sensor needs very little,
/// the raw magnetometer path a lot more.
const _fusedTau = 0.08, _fallbackTau = 0.35;

/// Redraw limit, in microseconds between frames. About 30 fps, matching sensors.
const _minFrameMicros = 30000;

class SkyViewScreen extends ConsumerStatefulWidget {
  const SkyViewScreen({super.key});
  @override
  ConsumerState<SkyViewScreen> createState() => _SkyViewScreenState();
}

class _SkyViewScreenState extends ConsumerState<SkyViewScreen>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  // Sensors.
  StreamSubscription<RotationVectorSample>? _rotationSub;
  StreamSubscription<List<double>>? _gravitySub, _magneticSub;
  Timer? _firstSampleTimer, _clockTimer;
  bool _fallback = false, _active = true;
  List<double>? _gravity, _magnetic;
  DateTime? _lastSampleAt;
  Quat? _target;
  int _displayRotation = 0;
  bool _landscape = false;
  SkyAccuracy _accuracy = SkyAccuracy.unknown;
  bool _hideCalibrationPrompt = false;

  // Drawing.
  late final Ticker _ticker = createTicker(_onFrame);
  final _pose = ValueNotifier<SkyPose?>(null);
  final _labels = SkyLabelCache();
  AttitudeSmoother _smoother = AttitudeSmoother(tau: _fusedTau);

  /// Real time between sensor readings. Frames stop while the phone rests, but
  /// the smoother still has to see how fast the readings are changing.
  final _sampleClock = Stopwatch()..start();
  Duration _lastFrame = Duration.zero;
  List<SkyFix> _fixes = const [];
  DateTime? _fixesAt;
  Size _mapSize = Size.zero;
  SkyStarLayer? _stars;
  SkyFrame? _frame;
  bool _showConstellations = true;

  // Aircraft. Off unless the person turns them on.
  late final SkyAircraftTracker _tracker;
  bool _showAircraft = false, _aircraftNoticeSeen = false;

  /// Set once the person uses the switch, so a slow settings load cannot
  /// undo their choice.
  bool _aircraftTouched = false;

  // Satellites. Off unless the person turns them on.
  late final SkySatelliteTracker _satTracker;
  bool _showSatellites = false,
      _satelliteNoticeSeen = false,
      _satellitesTouched = false;
  List<SkySatelliteFix> _satellites = const [];
  List<SkyAircraftFix> _aircraft = const [];

  /// When the precise fix was last asked for; null while the layer is off.
  DateTime? _preciseAskedAt;
  int _preciseGeneration = 0;

  /// The precise read in flight, cancelled as soon as polling stops.
  SkyPreciseRead? _preciseRead;

  /// False while another route (a page, dialog or sheet) covers the map with
  /// the app still in the foreground.
  bool _routeVisible = true;

  // Location.
  WeatherLocationRequest? _locationRequest;
  CoarseLocation? _cell;
  bool _wantDeviceLocation = true, _locating = false, _asking = false;
  LocationUnavailableReason? _locationProblem;
  int _generation = 0;

  // Calibration.
  double? _declinationOverride;
  SkyAlignment _alignment = SkyAlignment.none;
  bool _aligning = false;
  String? _notice;

  DateTime _now() => ref.read(skyClockProvider)().toUtc();

  bool get _epochSupported {
    final year = _now().year;
    return year >= 1800 && year <= 2050;
  }

  WmmField? get _wmm {
    final cell = _cell;
    if (cell == null) return null;
    return wmmField(cell.latitude, cell.longitude, wmmDecimalYear(_now()));
  }

  /// East-positive. Null only if the model has expired and nothing was entered:
  /// the map then runs on magnetic north and says so.
  double? get _declination => _declinationOverride ?? _wmm?.declination;

  @override
  void initState() {
    super.initState();
    registerSkyCatalogLicense();
    _tracker = SkyAircraftTracker(
      ref.read(skyAircraftSourceProvider),
      _now,
      ref.read(skyAircraftCooldownStoreProvider),
    )..addListener(_onAircraft);
    _satTracker = SkySatelliteTracker(
      ref.read(skySatelliteLoaderProvider),
      _now,
    )..addListener(_onSatellites);
    WidgetsBinding.instance.addObserver(this);
    unawaited(_loadCalibration());
    unawaited(_loadStars());
    _startSensors();
    _startClock();
    WidgetsBinding.instance.addPostFrameCallback((_) => _askForLocation());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final visible = ModalRoute.isCurrentOf(context) ?? true;
    if (visible == _routeVisible) return;
    _routeVisible = visible;
    // After this build: the tracker notifies, which sets state.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(_syncAircraft);
    });
  }

  @override
  void dispose() {
    _generation++;
    _locationRequest?.cancel();
    _stopSensors();
    _clockTimer?.cancel();
    _stopPreciseRead();
    _tracker.dispose();
    _satTracker.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _ticker.dispose();
    _pose.dispose();
    _labels.dispose();
    super.dispose();
  }

  // --- Lifecycle ---------------------------------------------------------

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        if (_active) return;
        _active = true;
        _startSensors();
        _startClock();
        // A device-derived cell needs a fresh read and permission check.
        if (_wantDeviceLocation && _cell == null) unawaited(_readLocation());
      case AppLifecycleState.inactive:
        // Keep going: Android's own permission dialog puts the app here, and so
        // does the notification shade. Neither hides the map for long.
        return;
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        if (!_active) return;
        _active = false;
        _stopSensors();
        _clockTimer?.cancel();
        _generation++;
        _locationRequest?.cancel();
        _locationRequest = null;
        _locating = false;
        if (_wantDeviceLocation) {
          _cell = null;
          _fixes = const [];
        }
    }
    _syncAircraft();
    if (mounted) setState(() {});
  }

  void _startClock() {
    _clockTimer?.cancel();
    _clockTimer = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (!mounted || !_active) return;
      final now = _now();
      final last = _lastSampleAt;
      if (last != null &&
          (now.isBefore(last) || now.difference(last) > _staleAfter)) {
        _clearAttitude();
      }
      _refreshFixes();
      _syncAircraft();
      setState(() {});
    });
  }

  // --- Sensors -----------------------------------------------------------

  void _startSensors() {
    final sensors = ref.read(skySensorsProvider);
    _firstSampleTimer = Timer(_firstSampleWait, _startFallback);
    try {
      _rotationSub = sensors.rotationVector.listen(
        _onRotationVector,
        onError: (Object _) => _startFallback(),
      );
    } catch (_) {
      _startFallback();
    }
  }

  void _stopSensors() {
    _firstSampleTimer?.cancel();
    _firstSampleTimer = null;
    _rotationSub?.cancel();
    _rotationSub = null;
    _stopFallback();
    _fallback = false; // Resume tries the fused sensor first again.
    _clearAttitude();
  }

  void _stopFallback() {
    _gravitySub?.cancel();
    _gravitySub = null;
    _magneticSub?.cancel();
    _magneticSub = null;
    _gravity = null;
    _magnetic = null;
  }

  void _clearAttitude() {
    _target = null;
    _lastSampleAt = null;
    _smoother = AttitudeSmoother(tau: _fallback ? _fallbackTau : _fusedTau);
    _accuracy = SkyAccuracy.unknown;
    _ticker.stop();
    _pose.value = null;
  }

  void _onRotationVector(RotationVectorSample sample) {
    if (!mounted || !_active) return;
    _firstSampleTimer?.cancel();
    _firstSampleTimer = null;
    final wasFallback = _fallback;
    if (wasFallback) {
      _fallback = false;
      _stopFallback();
      _smoother = AttitudeSmoother(tau: _fusedTau)..current = _smoother.current;
    }
    _displayRotation = sample.displayRotation;
    final accuracy = rotationVectorAccuracy(
      sample.status,
      sample.headingAccuracy,
    );
    final changed = accuracy != _accuracy || wasFallback || _target == null;
    _accuracy = accuracy;
    _accept(sample.attitude);
    if (changed) setState(() {});
  }

  void _startFallback() {
    _firstSampleTimer?.cancel();
    _firstSampleTimer = null;
    if (!mounted || !_active || _fallback) return;
    final sensors = ref.read(skySensorsProvider);
    void failed(Object _) {
      if (mounted) setState(_clearAttitude);
    }

    setState(() {
      _fallback = true;
      _smoother = AttitudeSmoother(tau: _fallbackTau)
        ..current = _smoother.current;
    });
    try {
      _gravitySub = sensors.gravity.listen((v) {
        _gravity = v;
        _onFallbackSample();
      }, onError: failed);
      _magneticSub = sensors.magnetic.listen((v) {
        _magnetic = v;
        _onFallbackSample();
      }, onError: failed);
    } catch (e) {
      failed(e);
    }
  }

  void _onFallbackSample() {
    final gravity = _gravity, magnetic = _magnetic;
    if (!mounted || !_active || gravity == null || magnetic == null) return;
    final attitude = magneticAttitudeFromVectors(gravity, magnetic);
    if (attitude == null) return; // The staleness timer handles a long gap.
    _displayRotation = inferDisplayRotation(
      landscape: _landscape,
      gravityX: gravity[0],
    );
    final accuracy = fallbackAccuracy(
      Vec3(magnetic[0], magnetic[1], magnetic[2]).length,
    );
    final changed = accuracy != _accuracy || _target == null;
    _accuracy = accuracy;
    _accept(attitude);
    if (changed) setState(() {});
  }

  void _accept(Quat attitude) {
    _target = attitude;
    _lastSampleAt = _now();
    _refreshFixes();
    final sinceSample = _sampleClock.elapsedMicroseconds / 1e6;
    _sampleClock.reset();
    _smoother.observe(attitude, sinceSample);
    // A resting phone asks for no frames at all, even though samples still come.
    if (_smoother.wantsFrames(attitude) && !_ticker.isActive) {
      _lastFrame = Duration.zero;
      _ticker.start();
    }
  }

  void _onFrame(Duration elapsed) {
    final target = _target;
    if (target == null) {
      _ticker.stop();
      return;
    }
    final micros = (elapsed - _lastFrame).inMicroseconds;
    if (_smoother.current != null && micros < _minFrameMicros) return;
    _lastFrame = elapsed;
    final seconds = micros.clamp(_minFrameMicros, 100000) / 1e6;
    if (_smoother.step(target, seconds) || _pose.value == null) {
      _publishPose();
    } else {
      // Settled inside the dead band: draw nothing until the next real move.
      _ticker.stop();
    }
  }

  SkyPose? _unalignedPose() {
    final attitude = _smoother.current;
    if (attitude == null) return null;
    return SkyPose.from(
      attitude,
      declination: _declination ?? 0,
      displayRotation: _displayRotation,
    );
  }

  void _publishPose() {
    final attitude = _smoother.current;
    if (attitude == null) return;
    _pose.value = SkyPose.from(
      attitude,
      declination: _declination ?? 0,
      alignment: _alignment,
      displayRotation: _displayRotation,
    );
  }

  void _refreshFixes() {
    final cell = _cell;
    if (cell == null || !_epochSupported) {
      if (_fixes.isNotEmpty) _fixes = const [];
      return;
    }
    final now = _now();
    final last = _fixesAt;
    if (_fixes.isNotEmpty &&
        last != null &&
        !now.isBefore(last) &&
        now.difference(last) < const Duration(seconds: 5)) {
      return;
    }
    _fixes = computeSky(now, cell);
    // Same moment as the fixes, so named stars and dots stay in register.
    _frame = SkyFrame.at(now, cell);
    _fixesAt = now;
  }

  // --- Location ----------------------------------------------------------

  Future<void> _askForLocation() async {
    if (!mounted || _asking) return;
    _asking = true;
    try {
      var permission = await Geolocator.checkPermission();
      if (!mounted) return;
      if (permission == LocationPermission.denied) {
        final allowed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            content: const Text(
              'Sky View uses your rough location (about 11 km) to place the '
              'stars. It stays on this phone.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Enter it myself'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Continue'),
              ),
            ],
          ),
        );
        if (!mounted) return;
        if (allowed != true) {
          setState(() {
            _locationProblem = LocationUnavailableReason.permissionDenied;
          });
          return;
        }
        permission = await Geolocator.requestPermission();
        if (!mounted) return;
      }
      if (permission == LocationPermission.deniedForever ||
          permission == LocationPermission.denied) {
        setState(() {
          _locationProblem = permission == LocationPermission.denied
              ? LocationUnavailableReason.permissionDenied
              : LocationUnavailableReason.permissionBlocked;
        });
        return;
      }
      await _readLocation();
    } catch (_) {
      if (mounted) {
        setState(() {
          _locationProblem = LocationUnavailableReason.noFix;
        });
      }
    } finally {
      _asking = false;
    }
  }

  /// Reads only. Asking is [_askForLocation]'s job, once, with its reason shown.
  Future<void> _readLocation() async {
    if (!mounted || !_active || _locating) return;
    final generation = ++_generation;
    setState(() {
      _locating = true;
      _locationProblem = null;
    });
    final request = ref.read(weatherLocationResolverProvider).request();
    _locationRequest = request;
    final result = await request.result;
    if (!mounted || generation != _generation || !_active) return;
    setState(() {
      _locating = false;
      _locationProblem = result.reason;
      final location = result.location;
      if (location != null) _useCell(location);
    });
  }

  void _useCell(CoarseLocation cell) {
    _cell = cell;
    _fixes = const [];
    _fixesAt = null;
    _refreshFixes();
    _publishPose();
    _syncAircraft();
  }

  // --- Aircraft ----------------------------------------------------------

  /// Starts or stops polling to match the switch, the lifecycle and the cell,
  /// and places the latest positions for now.
  void _syncAircraft() {
    // Never a request before the notice was accepted, whatever the stored
    // switch says.
    _tracker.update(
      enabled: _showAircraft && _aircraftNoticeSeen,
      active: _active && _routeVisible,
      cell: _cell,
    );
    if (_tracker.polling) {
      _readPrecise();
    } else {
      // The tracker dropped the fix; a later start reads a fresh one.
      _stopPreciseRead();
    }
    _aircraft = _tracker.place();
    _satTracker.update(
      enabled: _showSatellites && _satelliteNoticeSeen,
      active: _active && _routeVisible,
      cell: _cell,
    );
    _satellites = _satTracker.place();
  }

  void _onSatellites() {
    if (!mounted) return;
    setState(() => _satellites = _satTracker.place());
  }

  Future<void> _toggleSatellites() async {
    if (!_showSatellites && !_satelliteNoticeSeen) {
      final accepted = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Show satellites?'),
          content: const SingleChildScrollView(
            child: Text('$satellitePrivacyNotice\n\n$satelliteAttribution'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Not now'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Show satellites'),
            ),
          ],
        ),
      );
      if (!mounted || accepted != true) return;
      _satelliteNoticeSeen = true;
    }
    setState(() {
      _satellitesTouched = true;
      _showSatellites = !_showSatellites;
      _syncAircraft();
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_satellitesKey, _showSatellites);
      await prefs.setBool(_satelliteNoticeKey, _satelliteNoticeSeen);
    } catch (_) {
      // No store on this platform: the choice lasts for this session only.
    }
  }

  void _onAircraft() {
    if (!mounted) return;
    if (_tracker.polling) _readPrecise();
    setState(() => _aircraft = _tracker.place());
  }

  /// Asks for the phone's precise fix at most once a minute while the
  /// aircraft layer is polling. Only the tracker's placement sees it; the
  /// request to adsb.lol takes the cell alone.
  void _readPrecise() {
    final now = _now();
    final asked = _preciseAskedAt;
    if (asked != null &&
        !now.isBefore(asked) &&
        now.difference(asked) < const Duration(minutes: 1)) {
      return;
    }
    _preciseAskedAt = now;
    _preciseRead?.cancel();
    final generation = ++_preciseGeneration;
    final read = _preciseRead = ref
        .read(skyPreciseLocationSourceProvider)
        .read();
    unawaited(
      read.result.then((fix) {
        if (!mounted || generation != _preciseGeneration || !_tracker.polling) {
          return;
        }
        _preciseRead = null;
        _tracker.precise = fix;
      }),
    );
  }

  /// Stops any precise read in flight (the platform request with it) and
  /// ignores whatever it would still deliver.
  void _stopPreciseRead() {
    _preciseGeneration++;
    _preciseAskedAt = null;
    _preciseRead?.cancel();
    _preciseRead = null;
  }

  Future<void> _toggleAircraft() async {
    if (!_showAircraft && !_aircraftNoticeSeen) {
      final accepted = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Show live aircraft?'),
          content: const SingleChildScrollView(
            child: Text('$aircraftPrivacyNotice\n\n$aircraftAttribution'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Not now'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Show aircraft'),
            ),
          ],
        ),
      );
      if (!mounted || accepted != true) return;
      _aircraftNoticeSeen = true;
    }
    setState(() {
      _aircraftTouched = true;
      _showAircraft = !_showAircraft;
      _syncAircraft();
    });
    unawaited(_saveAircraft());
  }

  Future<void> _saveAircraft() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_aircraftKey, _showAircraft);
      await prefs.setBool(_aircraftNoticeKey, _aircraftNoticeSeen);
    } catch (_) {
      // No store on this platform: the choice lasts for this session only.
    }
  }

  // --- Stars -------------------------------------------------------------

  Future<void> _loadStars() async {
    try {
      final catalog = await loadSkyStarCatalog();
      if (mounted) setState(() => _stars = SkyStarLayer(catalog));
    } catch (_) {
      // A damaged install still gets the built-in brightest stars.
    }
  }

  void _toggleConstellations() {
    setState(() => _showConstellations = !_showConstellations);
    unawaited(_saveConstellations());
  }

  Future<void> _saveConstellations() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_constellationsKey, _showConstellations);
    } catch (_) {
      // No store on this platform: the choice lasts for this session only.
    }
  }

  // --- Calibration -------------------------------------------------------

  Future<void> _loadCalibration() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!mounted) return;
      final azimuth = prefs.getDouble(_alignAzimuthKey);
      final altitude = prefs.getDouble(_alignAltitudeKey);
      setState(() {
        _declinationOverride = prefs.getDouble(_declinationKey);
        _showConstellations = prefs.getBool(_constellationsKey) ?? true;
        if (!_aircraftTouched) {
          _aircraftNoticeSeen = prefs.getBool(_aircraftNoticeKey) ?? false;
          // Never on without the notice having been shown.
          _showAircraft =
              _aircraftNoticeSeen && (prefs.getBool(_aircraftKey) ?? false);
          _syncAircraft();
        }
        if (!_satellitesTouched) {
          _satelliteNoticeSeen = prefs.getBool(_satelliteNoticeKey) ?? false;
          _showSatellites =
              _satelliteNoticeSeen && (prefs.getBool(_satellitesKey) ?? false);
          _syncAircraft();
        }
        if (azimuth != null && altitude != null) {
          _alignment = SkyAlignment(azimuth, altitude);
        }
        _publishPose();
      });
    } catch (_) {
      // No store on this platform: calibration lasts for this session only.
    }
  }

  Future<void> _saveCalibration() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final override = _declinationOverride;
      if (override == null) {
        await prefs.remove(_declinationKey);
      } else {
        await prefs.setDouble(_declinationKey, override);
      }
      if (_alignment.isSet) {
        await prefs.setDouble(_alignAzimuthKey, _alignment.azimuth);
        await prefs.setDouble(_alignAltitudeKey, _alignment.altitude);
      } else {
        await prefs.remove(_alignAzimuthKey);
        await prefs.remove(_alignAltitudeKey);
      }
    } catch (_) {
      // Same as above: kept in memory only.
    }
  }

  void _alignOn(SkyFix fix) {
    final pose = _unalignedPose();
    final solved = pose == null
        ? null
        : SkyAlignment.solve(pose, fix.horizontal);
    setState(() {
      if (solved == null) {
        _notice =
            '${fix.object.name} is too far from where the phone points, or '
            'too high to align on. Aim at it and try again.';
        return;
      }
      _alignment = solved;
      _aligning = false;
      _notice =
          'Aligned on ${fix.object.name}: '
          '${solved.azimuth.toStringAsFixed(1)}° across, '
          '${solved.altitude.toStringAsFixed(1)}° up.';
      _publishPose();
    });
    unawaited(_saveCalibration());
  }

  void _resetAlignment() {
    setState(() {
      _alignment = SkyAlignment.none;
      _aligning = false;
      _notice = 'Alignment reset.';
      _publishPose();
    });
    unawaited(_saveCalibration());
  }

  // --- Interaction -------------------------------------------------------

  void _select(SkyFix fix) {
    if (_aligning) {
      _alignOn(fix);
    } else {
      _details(fix);
    }
  }

  void _onTapMap(TapUpDetails details) {
    final pose = _pose.value;
    if (pose == null) return;
    final tap = details.localPosition;
    // A named object under the finger wins, then a constellation's name, then
    // the dots, then a named object a little further away.
    if (!_aligning) {
      final plane = skyAircraftAt(tap, _aircraft, pose, _mapSize);
      if (plane != null) {
        _aircraftDetails(plane);
        return;
      }
      final satellite = skySatelliteAt(tap, _satellites, pose, _mapSize);
      if (satellite != null) {
        _satelliteDetails(satellite);
        return;
      }
    }
    final close = skyObjectAt(tap, _fixes, pose, _mapSize, reach: 20);
    if (close != null) {
      _select(close);
      return;
    }
    final layer = _stars, frame = _frame;
    if (layer != null && frame != null && _fixes.isNotEmpty) {
      final projection = SkyProjection(pose, _mapSize);
      if (_showConstellations && !_aligning) {
        final constellation = skyConstellationAt(
          tap,
          layer.catalog,
          projection,
          frame,
          _labels,
        );
        if (constellation != null) {
          _constellationDetails(constellation);
          return;
        }
      }
      final star = layer.starAt(tap, projection, frame);
      if (star != null) {
        final object = layer.catalog.object(star);
        _select(SkyFix(object, observedHorizontal(object, _now(), _cell!)));
        return;
      }
    }
    final fix = skyObjectAt(tap, _fixes, pose, _mapSize);
    if (fix != null) _select(fix);
  }

  void _aircraftDetails(SkyAircraftFix fix) {
    final r = fix.report;
    final age =
        _now().difference(_tracker.snapshot?.receivedAt ?? _now()) +
        r.positionAge;
    final precise = _tracker.usesPrecise;
    final direction = precise
        ? 'Direction is worked out on this phone from your precise location, '
              'which is not sent or saved.'
        : 'Direction is approximate: it is worked out from your rough '
              '(about 11 km) location, so a plane close by can be tens of '
              'degrees off; one far away, a few.';
    final lines = [
      'Altitude: ${skyAircraftLabel(fix).split(' ').skip(1).join(' ')} '
          '(${r.geometric ? 'GPS' : 'pressure'})',
      if (r.track case final track?)
        'Heading: ${track.round()}° (${_compass[((track + 22.5) % 360 ~/ 45) % 8]})',
      if (r.groundSpeed case final speed?) 'Speed: ${speed.round()} knots',
      '${precise ? 'Seen from here' : 'Seen from your area'}: '
          '${fix.look.azimuth.round()}° around, '
          '${fix.look.elevation.round()}° up, '
          '${(fix.look.range / 1000).round()} km away',
      'Position ${age.inSeconds} s old'
          '${fix.stale ? ', shown where last heard' : ''}',
      'ICAO address: ${r.hex.toUpperCase()}',
    ];
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(r.callsign ?? 'Aircraft'),
        content: SingleChildScrollView(
          child: Text(
            '${lines.join('\n')}\n\n$direction\n\n$aircraftAttribution',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Done'),
          ),
        ],
      ),
    );
  }

  void _satelliteDetails(SkySatelliteFix fix) {
    final s = fix.satellite;
    final now = _now();
    final age = now.difference(s.elements.epoch.toUtc());
    final next = fix.isIss ? _satTracker.nextPass(s.norad) : null;
    final lines = [
      'Catalog number: ${s.norad}',
      'Seen from your area: ${fix.azimuth.round()}° around, '
          '${fix.elevation.round()}° up, ${fix.rangeKm.round()} km away',
      fix.sunlit
          ? 'In sunlight: visible if your sky is dark.'
          : 'In Earth\'s shadow: not visible now.',
      'Orbit data ${age.inHours < 48 ? '${age.inHours} hours' : '${age.inDays} days'} old',
      if (next != null)
        'Next pass above 10°: highest at '
            '${next.toUtc().toIso8601String().substring(11, 16)} UTC '
            '${next.toUtc().toIso8601String().substring(0, 10)}',
    ];
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(fix.isIss ? 'International Space Station' : s.name),
        content: SingleChildScrollView(
          child: Text(
            '${lines.join('\n')}\n\nPosition from the SGP4 orbit model, '
            'good to a fraction of a degree for fresh orbit data.'
            '\n\n$satelliteAttribution',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Done'),
          ),
        ],
      ),
    );
  }

  void _constellationDetails(SkyConstellation constellation) {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(constellation.name),
        content: Text(
          'Abbreviation: ${constellation.abbreviation}\n\n'
          'One of the 88 constellations of the International Astronomical '
          'Union. The lines are a common way to draw it, not an official shape.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Done'),
          ),
        ],
      ),
    );
  }

  void _details(SkyFix fix) {
    final object = fix.object;
    final horizontal = fix.horizontal;
    final events = nextHorizonEvents(object, _now(), _cell!);
    String time(DateTime? value) => value == null
        ? 'Not found in next 24h'
        : '${value.toIso8601String().substring(0, 16).replaceFirst('T', ' ')} UTC';
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(object.name),
        content: SingleChildScrollView(
          child: Text(
            '${object.id} ${object.constellation}\n'
            '${object.magnitude.isNaN ? '' : 'Magnitude ${object.magnitude.toStringAsFixed(2)}\n'}'
            'J2000 RA ${object.position.ra.toStringAsFixed(2)}°, Dec ${object.position.dec.toStringAsFixed(2)}°\n'
            'Azimuth ${horizontal.azimuth.toStringAsFixed(1)}°, altitude ${horizontal.altitude.toStringAsFixed(1)}°\n'
            'Geometric, approximate position; no atmospheric refraction.\n\n'
            'Approximate geometric rise/set — next 24h\n'
            '${events == null ? 'Unavailable: the full window exceeds 1800–2050.' : 'Rise: ${time(events.rise)}\nSet: ${time(events.set)}'}\n'
            'Object centre at a flat horizon; terrain and refraction change observed times. '
            'Brief grazing crossings may be missed.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Done'),
          ),
        ],
      ),
    );
  }

  Future<void> _settings() async {
    var lat = _cell?.latitude.toStringAsFixed(1) ?? '';
    var lon = _cell?.longitude.toStringAsFixed(1) ?? '';
    var dec = _declinationOverride?.toString() ?? '';
    var invalid = false;
    final auto = _wmm;
    final result = await showDialog<(CoarseLocation, double?)>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: const Text('Location and compass'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Coordinates round to 0.1° and stay on this phone.'),
                for (final field in [
                  (lat, 'Latitude', (String v) => lat = v),
                  (lon, 'Longitude', (String v) => lon = v),
                  (
                    dec,
                    'Declination override (° east, optional)',
                    (String v) => dec = v,
                  ),
                ])
                  TextFormField(
                    initialValue: field.$1,
                    onChanged: field.$3,
                    decoration: InputDecoration(labelText: field.$2),
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                      signed: true,
                    ),
                  ),
                const SizedBox(height: 8),
                Text(
                  auto == null
                      ? 'Leave the override blank to compute declination '
                            'automatically once the location is set.'
                      : 'Leave the override blank to use '
                            '${_describeDeclination(auto.declination)}, '
                            'computed here from WMM2025.',
                ),
                if (invalid)
                  const Text(
                    'Enter finite latitude ±90, longitude ±180 and declination ±180.',
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () {
                final a = double.tryParse(lat), b = double.tryParse(lon);
                final blank = dec.trim().isEmpty;
                final c = blank ? null : double.tryParse(dec);
                if (a == null ||
                    b == null ||
                    (!blank && c == null) ||
                    !a.isFinite ||
                    !b.isFinite ||
                    a.abs() > 90 ||
                    b.abs() > 180 ||
                    (c != null && (!c.isFinite || c.abs() > 180))) {
                  update(() => invalid = true);
                  return;
                }
                Navigator.pop(context, (CoarseLocation.round(a, b), c));
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    if (result == null || !mounted) return;
    final (cell, override) = result;
    setState(() {
      _declinationOverride = override;
      if (cell != _cell) {
        // Typed by hand: stop any device read that could overwrite it.
        _generation++;
        _locationRequest?.cancel();
        _locating = false;
        _wantDeviceLocation = false;
        _locationProblem = null;
        _useCell(cell);
      } else {
        _publishPose();
      }
    });
    unawaited(_saveCalibration());
  }

  void _about() {
    final catalog = _stars?.catalog;
    final contents = catalog == null
        ? 'Shows the ${brightStars.length} brightest catalog stars, the Sun, '
              'the Moon and seven planets.'
        : 'Shows ${catalog.starCount} stars, down to about what a dark sky '
              'shows the naked eye, with names on the ${brightStars.length} '
              'brightest. Also the ${catalog.constellations.length} '
              'constellations, the Sun, the Moon and seven planets.';
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('About this map'),
        content: SingleChildScrollView(
          child: Text(
            '${_networkUse()}\n\n'
            '$contents Positions are approximate and geometric: atmospheric '
            'refraction is not included, so objects near the horizon look a '
            'little higher in the real sky.\n\n'
            'Compass error of several degrees is normal on a phone. "Align on a '
            'star" corrects it.\n\n'
            'Your location is rounded to about 11 km'
            '${_showAircraft ? '.' : ' and never leaves this phone.'}',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => showLicensePage(context: context),
            child: const Text('Catalog licenses'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Done'),
          ),
        ],
      ),
    );
  }

  // --- Display -----------------------------------------------------------

  static String _describeDeclination(double degrees) =>
      '${degrees.abs().toStringAsFixed(1)}° ${degrees < 0 ? 'west' : 'east'}';

  static const _compass = ['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'];

  static String _describePointing(Horizontal at) {
    if (at.altitude > 85) return 'Pointing straight up';
    if (at.altitude < -85) return 'Pointing straight down';
    final name = _compass[((at.azimuth + 22.5) % 360 ~/ 45) % 8];
    final height = at.altitude >= 0
        ? '${at.altitude.round()}° up'
        : '${(-at.altitude).round()}° below the horizon';
    return 'Facing $name (${at.azimuth.round()}°), $height';
  }

  /// The IAU constellation under the ring, from its official boundaries.
  SkyConstellation? _ringConstellation(SkyPose pose) {
    final catalog = _stars?.catalog, frame = _frame;
    if (catalog == null || frame == null || _fixes.isEmpty) return null;
    final at = frame.toCatalog(pose.forward);
    return catalog.constellationAt(
      math.atan2(at.y, at.x) * 180 / math.pi,
      math.asin(at.z.clamp(-1.0, 1.0)) * 180 / math.pi,
    );
  }

  /// Objects in or near the reticle, nearest first.
  List<(SkyFix, double)> _nearReticle(SkyPose pose) {
    final at = pose.boresight;
    final near = <(SkyFix, double)>[];
    for (final fix in _fixes) {
      if (fix.horizontal.altitude < 0) continue;
      final distance = angularDistance(
        Equatorial(fix.horizontal.azimuth, fix.horizontal.altitude),
        Equatorial(at.azimuth, at.altitude),
      );
      if (distance <= 15) near.add((fix, distance));
    }
    near.sort((a, b) => a.$2.compareTo(b.$2));
    return near.take(4).toList();
  }

  /// What the About dialog says about the network: nothing used unless a
  /// live layer is on, and then exactly what each one sends.
  String _networkUse() {
    if (!_showAircraft && !_showSatellites) {
      return 'Drawn from calculation, offline. It uses no camera and no '
          'network. Live aircraft and satellites are off.';
    }
    return [
      'Drawn from calculation. It uses no camera. These layers use the '
          'network:',
      if (_showAircraft) '$aircraftPrivacyNotice\n\n$aircraftAttribution',
      if (_showSatellites) '$satellitePrivacyNotice\n\n$satelliteAttribution',
    ].join('\n\n');
  }

  String get _satelliteStatus {
    final problem = _satTracker.problem == SatelliteProblem.unavailable
        ? 'orbit download failed, will retry later. '
        : '';
    final catalog = _satTracker.catalog;
    if (catalog == null) {
      return 'Satellites (CelesTrak): '
          '${problem.isEmpty ? 'loading…' : problem.trim()}';
    }
    if (_cell == null) return 'Satellites: waiting for a location.';
    final sunlit = _satellites.where((s) => s.sunlit).length;
    return 'Satellites (CelesTrak): $problem${_satellites.length} above the '
        'horizon, $sunlit in sunlight.';
  }

  String get _aircraftStatus {
    if (_cell == null) return 'Aircraft: waiting for a location.';
    final problem = switch (_tracker.problem) {
      AircraftProblem.limited =>
        'adsb.lol\'s daily limit for this network is used up; try later.',
      AircraftProblem.unavailable => 'aircraft feed unavailable, retrying.',
      null => null,
    };
    final count = _aircraft.length;
    final what = _tracker.snapshot == null
        ? 'loading…'
        : _tracker.outOfDate
        ? 'data out of date.'
        : '$count above the horizon.';
    return 'Aircraft (adsb.lol, ODbL): ${problem ?? what}';
  }

  String? get _locationMessage {
    if (_cell != null) return null;
    if (_locating) return 'Finding your rough location…';
    return switch (_locationProblem) {
      LocationUnavailableReason.permissionBlocked => 'Location is turned off for this app. Enter your location to place the stars.',
      LocationUnavailableReason.servicesOff => 'Location is off on this phone. Enter your location to place the stars.',
      LocationUnavailableReason.noFix =>
        'Could not get a location. Enter yours to place the stars.',
      LocationUnavailableReason.permissionDenied =>
        'Enter your location to place the stars.',
      null => null,
    };
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    _landscape = size.width > size.height;
    _labels.fontFamily = Theme.of(context).textTheme.bodyMedium?.fontFamily;
    final pose = _pose.value;
    final near = pose == null ? const <(SkyFix, double)>[] : _nearReticle(pose);
    return Scaffold(
      backgroundColor: skyBackground,
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        title: const Text('Sky View'),
        backgroundColor: Colors.transparent,
        foregroundColor: Colors.white,
        elevation: 0,
        scrolledUnderElevation: 0,
        actions: [
          IconButton(
            tooltip: _showConstellations
                ? 'Hide constellations'
                : 'Show constellations',
            isSelected: _showConstellations,
            icon: const Icon(Icons.polyline_outlined),
            selectedIcon: const Icon(Icons.polyline),
            onPressed: _toggleConstellations,
          ),
          IconButton(
            tooltip: _showAircraft ? 'Hide aircraft' : 'Show live aircraft',
            isSelected: _showAircraft,
            icon: const Icon(Icons.airplanemode_off),
            selectedIcon: const Icon(Icons.airplanemode_active),
            onPressed: _toggleAircraft,
          ),
          IconButton(
            tooltip: _showSatellites ? 'Hide satellites' : 'Show satellites',
            isSelected: _showSatellites,
            icon: const Icon(Icons.satellite_alt_outlined),
            selectedIcon: const Icon(Icons.satellite_alt),
            onPressed: _toggleSatellites,
          ),
          IconButton(
            tooltip: 'Location and compass',
            icon: const Icon(Icons.tune),
            onPressed: _settings,
          ),
          IconButton(
            tooltip: 'About this map',
            icon: const Icon(Icons.info_outline),
            onPressed: _about,
          ),
        ],
      ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              _mapSize = constraints.biggest;
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapUp: _onTapMap,
                child: Semantics(
                  label: 'Sky map',
                  child: CustomPaint(
                    size: Size.infinite,
                    painter: SkyMapPainter(
                      pose: _pose,
                      fixes: _fixes,
                      aligning: _aligning,
                      labels: _labels,
                      stars: _stars,
                      frame: _frame,
                      constellations: _showConstellations,
                      aircraft: _aircraft,
                      satellites: _satellites,
                    ),
                  ),
                ),
              );
            },
          ),
          SafeArea(
            child: Align(
              alignment: Alignment.bottomCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: _panel(pose, near),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _panel(SkyPose? pose, List<(SkyFix, double)> near) {
    const dim = TextStyle(color: Color(0xFFB9C7DE), fontSize: 12);
    const bright = TextStyle(color: Colors.white, fontSize: 14);
    final locationMessage = _locationMessage;
    final declination = _declination;
    final wmm = _wmm;
    return Container(
      margin: const EdgeInsets.all(8),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      decoration: BoxDecoration(
        color: const Color(0xD9101A2C),
        borderRadius: BorderRadius.circular(12),
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (locationMessage != null) ...[
              Text(locationMessage, style: bright),
              if (!_locating)
                Wrap(
                  spacing: 8,
                  children: [
                    TextButton(
                      onPressed: _settings,
                      child: const Text('Enter location'),
                    ),
                    if (_locationProblem !=
                        LocationUnavailableReason.permissionBlocked)
                      TextButton(
                        onPressed: _askForLocation,
                        child: const Text('Use my location'),
                      )
                    else
                      TextButton(
                        onPressed: Geolocator.openAppSettings,
                        child: const Text('Open settings'),
                      ),
                  ],
                ),
            ],
            if (!_epochSupported)
              const Text(
                'Positions unavailable outside 1800–2050.',
                style: bright,
              ),
            if (_notice case final notice?)
              Row(
                children: [
                  Expanded(child: Text(notice, style: bright)),
                  IconButton(
                    tooltip: 'Dismiss',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(
                      Icons.close,
                      size: 18,
                      color: Colors.white70,
                    ),
                    onPressed: () => setState(() => _notice = null),
                  ),
                ],
              ),
            if (_aligning)
              const Text(
                'Aim the back of the phone at a star you can see, so it would sit '
                'behind the ring. Then tap that star on the map.',
                style: bright,
              ),
            if (_fallback && pose != null)
              const Text(
                'This phone has no fused motion sensor, so the map is less steady.',
                style: dim,
              ),
            if (_accuracy.low && !_hideCalibrationPrompt && pose != null)
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Compass needs calibrating: move the phone in a figure-eight, away from metal.',
                      style: bright,
                    ),
                  ),
                  TextButton(
                    onPressed: () =>
                        setState(() => _hideCalibrationPrompt = true),
                    child: const Text('Hide'),
                  ),
                ],
              ),
            if (wmm != null &&
                wmm.compassUnreliable &&
                _declinationOverride == null)
              const Text(
                'Close to a magnetic pole, a phone compass is unreliable.',
                style: dim,
              ),
            if (pose == null && locationMessage == null && _epochSupported)
              const Text('Waiting for the motion sensors…', style: bright),
            if (pose != null) ...[
              Text(_describePointing(pose.boresight), style: bright),
              if (_ringConstellation(pose) case final constellation?)
                Text('The ring is in ${constellation.name}', style: bright),
              Text(
                'Compass: ${_accuracy.label.toLowerCase()} · '
                '${declination == null ? 'magnetic north, uncorrected' : 'true north'}'
                '${_alignment.isSet ? ' · aligned' : ''}',
                style: dim,
              ),
            ],
            if (_showAircraft) Text(_aircraftStatus, style: dim),
            if (_showAircraft && _cell != null && !_tracker.usesPrecise)
              Text(
                aircraftApproximateNote,
                key: const ValueKey('sky-aircraft-approximate'),
                style: dim,
              ),
            if (_showSatellites) Text(_satelliteStatus, style: dim),
            if (near.isNotEmpty)
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final (fix, _) in near)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ActionChip(
                          visualDensity: VisualDensity.compact,
                          label: Text(fix.object.name),
                          onPressed: () => _select(fix),
                        ),
                      ),
                  ],
                ),
              ),
            if (pose != null && _fixes.isNotEmpty && near.isEmpty)
              const Text('Nothing bright near the ring.', style: dim),
            if (pose != null && _fixes.isNotEmpty)
              Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  TextButton(
                    onPressed: () => setState(() {
                      _aligning = !_aligning;
                      _notice = null;
                    }),
                    child: Text(_aligning ? 'Cancel align' : 'Align on a star'),
                  ),
                  if (_alignment.isSet)
                    TextButton(
                      onPressed: _resetAlignment,
                      child: const Text('Reset alignment'),
                    ),
                  const Text('Approximate, no refraction', style: dim),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
