import '../../../../core/constants/api_constants.dart';
import '../../../../services/api/api_client.dart';
import '../../../../services/crypto/station_signing.dart';
import 'mobile_station_status_service.dart';
import 'station_owner_api.dart';

/// Whether an account owns a weather station: a phone station, or any station
/// the server lists for it. Always reads fresh, and never prompts.
class StationOwnershipCheck {
  const StationOwnershipCheck(this._api);

  final ApiClient _api;

  /// True when any check found a station. False only when all three checks
  /// answered and none has one. Null (unknown) for anything less: signed out,
  /// offline, a service unavailable, the list switched off or cut short.
  Future<bool?> ownsStation(String address) async {
    final owner = address.trim().toLowerCase();
    final [ledger, phone, listed] = await Future.wait([
      _ledgerOwner(owner),
      _phoneStation(owner),
      _listedStation(),
    ]);
    if (ledger == true || phone == true || listed == true) return true;
    return ledger == false && phone == false && listed == false ? false : null;
  }

  /// Only the ownership service's own "not registered" answer is a no. A ledger
  /// that does not name this account is unknown: a signed-out read says the same.
  Future<bool?> _ledgerOwner(String owner) async {
    try {
      final ledger = await DioStationOwnerApi(
        _api.dio,
      ).readLedger(deriveMobileStationId(owner));
      return ledger.isOwner ? true : null;
    } on StationOwnerException catch (e) {
      return e.refusal == StationOwnerRefusal.stationNotRegistered
          ? false
          : null;
    } catch (_) {
      return null;
    }
  }

  Future<bool?> _phoneStation(String owner) async {
    final status = await MobileStationStatusService(
      apiClient: _api,
    ).fetch(owner);
    return switch (status.phase) {
      MobileStationPhase.none => false,
      MobileStationPhase.dbOnly ||
      MobileStationPhase.submitted ||
      MobileStationPhase.onChain => true,
      MobileStationPhase.unknown => null,
    };
  }

  /// `GET /api/weather/stations/mine`: the signed-in wallet's own stations.
  Future<bool?> _listedStation() async {
    try {
      final response = await _api.dio.get<dynamic>(ApiConstants.myStations);
      final body = response.data;
      if (body is! Map || body['success'] != true) return null;
      final stations = body['stations'];
      if (stations is! List) return null;
      if (stations.isNotEmpty) return true;
      // `passkey` marks a wallet type the list does not cover yet.
      if (body['truncated'] != false || body.containsKey('passkey')) {
        return null;
      }
      return false;
    } catch (_) {
      return null;
    }
  }
}
