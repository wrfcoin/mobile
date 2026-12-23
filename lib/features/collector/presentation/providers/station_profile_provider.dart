import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/constants/api_constants.dart';
import '../../../../services/api/api_client.dart';
import '../../../../services/api/api_response.dart';

/// What the operator profile says about a station. A null value was not in
/// the answer: it is unknown, not zero. The endpoint has no online state,
/// uptime, coverage, sensor values or station model, so none are kept here.
class StationProfile {
  final String id;
  final String name;
  final DateTime? memberSince;
  final int? totalReadings;

  /// Average quality score of the readings, 0 to 100. Null without readings.
  final double? quality;

  /// Place among all contributors by number of readings; 1 is the most.
  final int? rank;

  const StationProfile({
    required this.id,
    required this.name,
    this.memberSince,
    this.totalReadings,
    this.quality,
    this.rank,
  });

  String get readingsText {
    final count = totalReadings;
    if (count == null) return 'Unavailable';
    if (count == 0) return 'None yet';
    if (count >= 1000000) return '${(count / 1000000).toStringAsFixed(1)}M';
    if (count >= 1000) return '${(count / 1000).toStringAsFixed(1)}K';
    return '$count';
  }
}

/// The server answered that it has no profile for this station.
class StationProfileNotFound implements Exception {
  const StationProfileNotFound();
}

/// Provides a [StationProfile] for a given wallet address (operator).
///
/// Makes a real HTTP call to GET /api/operators/:walletAddress/profile.
final stationProfileProvider = FutureProvider.family<StationProfile, String>((
  ref,
  walletAddress,
) async {
  final apiClient = ref.read(apiClientProvider);
  return _loadProfile(apiClient, walletAddress);
});

Future<StationProfile> _loadProfile(
  ApiClient apiClient,
  String walletAddress,
) async {
  final Response<dynamic> response;
  try {
    response = await apiClient.dio.get(
      ApiConstants.operatorProfile(walletAddress),
    );
  } on DioException catch (e) {
    if (e.response?.statusCode == 404) throw const StationProfileNotFound();
    rethrow;
  }

  // Backend wraps the profile under a 'profile' key:
  // { success: true, profile: { ... } }
  final outer = unwrapMapPayload(response.data);
  final raw = outer['profile'];
  final data = raw is Map<String, dynamic> ? raw : outer;
  if (!data.containsKey('walletAddress') &&
      !data.containsKey('totalSubmissions')) {
    throw const FormatException('The answer is not an operator profile');
  }

  final displayName = data['displayName'];
  final shortAddr = walletAddress.length >= 10
      ? '${walletAddress.substring(0, 6).toUpperCase()}...${walletAddress.substring(walletAddress.length - 4).toUpperCase()}'
      : walletAddress.toUpperCase();
  final joinedAt = data['joinedAt'];
  final readings = _number(data['totalSubmissions'])?.toInt();
  final hasReadings = readings != null && readings > 0;
  final rank = _number(data['rank'])?.toInt();

  return StationProfile(
    id: walletAddress,
    name: displayName is String && displayName.isNotEmpty
        ? displayName
        : 'Station $shortAddr',
    memberSince: joinedAt is String ? DateTime.tryParse(joinedAt) : null,
    totalReadings: readings,
    // The server sends 0 when there is nothing to average.
    quality: hasReadings
        ? _number(data['qualityScore'])?.toDouble().clamp(0.0, 100.0)
        : null,
    rank: hasReadings && rank != null && rank > 0 ? rank : null,
  );
}

num? _number(Object? value) => value is num ? value : null;
