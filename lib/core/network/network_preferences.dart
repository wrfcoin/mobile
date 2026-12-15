import 'package:shared_preferences/shared_preferences.dart';

import 'app_network.dart';

/// Persist choices outside the dependency-free signing domain.
abstract final class NetworkPreferences {
  static const String prefsKey = 'wrfcoin.network.v1';

  /// Reads the saved choice. Call before any client or signer is built.
  static Future<NetworkProfile> load({SharedPreferences? prefs}) async {
    final p = prefs ?? await SharedPreferences.getInstance();
    return AppNetwork.activate(p.getString(prefsKey));
  }

  /// Saves [network] for the next start. The caller then closes the app; the
  /// running process keeps its current network until it exits.
  static Future<void> saveChoice(
    WrfNetwork network, {
    SharedPreferences? prefs,
  }) async {
    final profile = AppNetwork.catalog.profile(network);
    if (profile == null || !AppNetwork.catalog.selectable.contains(profile)) {
      throw StateError('${network.name} is not available in this build');
    }
    final p = prefs ?? await SharedPreferences.getInstance();
    await p.setString(prefsKey, network.name);
  }
}
