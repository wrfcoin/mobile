import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../../core/network/app_network.dart';

final collectorPreferencesProvider = Provider<CollectorPreferences>((ref) {
  return const CollectorPreferences();
});

class CollectorPreferences {
  const CollectorPreferences();

  static const _isCollectingKey = 'collector.isCollecting';
  static const _intervalMinutesKey = 'collector.intervalMinutes';
  static const _batteryThresholdKey = 'collector.batteryThreshold';
  // Older builds saved a 'WRF settled' figure summed from submit answers
  // (each one the lifetime total in base units). It was wrong, so it is
  // never read and is removed on the next save.
  static const _retiredRewardKeys = [
    'collector.rewardTotalsAvailable',
    'collector.earnedRewardWrf',
  ];
  // What was submitted belongs to the network it went to; the settings above
  // are the phone's, whatever the network.
  static String get _syncedSubmissionCountKey =>
      AppNetwork.scopedKey('collector.syncedSubmissionCount');
  static String get _lastSubmissionIdKey =>
      AppNetwork.scopedKey('collector.lastSubmissionId');
  static String get _lastCommitIdKey =>
      AppNetwork.scopedKey('collector.lastCommitId');
  static String get _lastSubmissionStatusKey =>
      AppNetwork.scopedKey('collector.lastSubmissionStatus');
  static String get _validationEventsKey =>
      AppNetwork.scopedKey('collector.validationEvents');
  static const _batteryAskedKey = 'collector.batteryExemptionAsked';
  static const _backgroundExplainedKey = 'collector.backgroundExplained';
  static const _maxValidationEvents = 40;

  /// The first-time explanation is shown until it is accepted.
  Future<bool> backgroundCollectionExplained() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_backgroundExplainedKey) ?? false;
  }

  Future<void> markBackgroundCollectionExplained() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_backgroundExplainedKey, true);
  }

  /// The battery question is asked once, whatever the answer was.
  Future<bool> batteryExemptionAsked() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_batteryAskedKey) ?? false;
  }

  Future<void> markBatteryExemptionAsked() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_batteryAskedKey, true);
  }

  /// Whether collection is on, as saved right now. Another isolate may have
  /// changed it, so this rereads the file.
  Future<bool> isCollectingNow() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    return prefs.getBool(_isCollectingKey) ?? false;
  }

  Future<CollectorPreferencesState> load() async {
    final prefs = await SharedPreferences.getInstance();
    return CollectorPreferencesState(
      isCollecting: prefs.getBool(_isCollectingKey) ?? false,
      intervalMinutes: prefs.getInt(_intervalMinutesKey) ?? 15,
      batteryThreshold: prefs.getInt(_batteryThresholdKey) ?? 15,
      syncedSubmissionCount: prefs.getInt(_syncedSubmissionCountKey) ?? 0,
      lastSubmissionId: prefs.getString(_lastSubmissionIdKey),
      lastCommitId: prefs.getString(_lastCommitIdKey),
      lastSubmissionStatus: prefs.getString(_lastSubmissionStatusKey),
    );
  }

  Future<void> save(CollectorPreferencesState state) async {
    final prefs = await SharedPreferences.getInstance();
    await Future.wait([
      prefs.setBool(_isCollectingKey, state.isCollecting),
      prefs.setInt(_intervalMinutesKey, state.intervalMinutes),
      prefs.setInt(_batteryThresholdKey, state.batteryThreshold),
      prefs.setInt(_syncedSubmissionCountKey, state.syncedSubmissionCount),
      for (final key in _retiredRewardKeys) prefs.remove(key),
      _setNullableString(
        prefs,
        key: _lastSubmissionIdKey,
        value: state.lastSubmissionId,
      ),
      _setNullableString(
        prefs,
        key: _lastCommitIdKey,
        value: state.lastCommitId,
      ),
      _setNullableString(
        prefs,
        key: _lastSubmissionStatusKey,
        value: state.lastSubmissionStatus,
      ),
    ]);
  }

  Future<void> _setNullableString(
    SharedPreferences prefs, {
    required String key,
    required String? value,
  }) {
    if (value == null || value.isEmpty) {
      return prefs.remove(key);
    }
    return prefs.setString(key, value);
  }

  Future<List<CollectorValidationEvent>> loadValidationEvents() async {
    final prefs = await SharedPreferences.getInstance();
    final entries =
        prefs.getStringList(_validationEventsKey) ?? const <String>[];
    return entries
        .map((entry) {
          try {
            return CollectorValidationEvent.fromJson(
              jsonDecode(entry) as Map<String, dynamic>,
            );
          } catch (_) {
            return null;
          }
        })
        .nonNulls
        .toList(growable: false);
  }

  Future<void> appendValidationEvent(CollectorValidationEvent event) async {
    final prefs = await SharedPreferences.getInstance();
    final existing =
        prefs.getStringList(_validationEventsKey)?.toList() ?? <String>[];
    existing.insert(0, jsonEncode(event.toJson()));
    if (existing.length > _maxValidationEvents) {
      existing.removeRange(_maxValidationEvents, existing.length);
    }
    await prefs.setStringList(_validationEventsKey, existing);
  }

  Future<void> clearValidationEvents() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_validationEventsKey);
  }
}

class CollectorPreferencesState {
  final bool isCollecting;
  final int intervalMinutes;
  final int batteryThreshold;
  final int syncedSubmissionCount;
  final String? lastSubmissionId;

  /// core4 commit id of the newest accepted reading; the proof card link is built from it.
  final String? lastCommitId;
  final String? lastSubmissionStatus;

  const CollectorPreferencesState({
    required this.isCollecting,
    required this.intervalMinutes,
    required this.batteryThreshold,
    this.syncedSubmissionCount = 0,
    this.lastSubmissionId,
    this.lastCommitId,
    this.lastSubmissionStatus,
  });

  CollectorPreferencesState copyWith({bool? isCollecting}) =>
      CollectorPreferencesState(
        isCollecting: isCollecting ?? this.isCollecting,
        intervalMinutes: intervalMinutes,
        batteryThreshold: batteryThreshold,
        syncedSubmissionCount: syncedSubmissionCount,
        lastSubmissionId: lastSubmissionId,
        lastCommitId: lastCommitId,
        lastSubmissionStatus: lastSubmissionStatus,
      );
}

class CollectorValidationEvent {
  final DateTime timestamp;
  final String code;
  final String message;

  const CollectorValidationEvent({
    required this.timestamp,
    required this.code,
    required this.message,
  });

  factory CollectorValidationEvent.fromJson(Map<String, dynamic> json) {
    return CollectorValidationEvent(
      timestamp: DateTime.parse(json['timestamp'] as String),
      code: json['code'] as String,
      message: json['message'] as String,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'timestamp': timestamp.toIso8601String(),
      'code': code,
      'message': message,
    };
  }
}
