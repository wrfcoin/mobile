import 'package:shared_preferences/shared_preferences.dart';

import '../../services/crypto/wallet_secure_storage.dart';
import 'app_network.dart';

/// Persist choices outside the dependency-free signing domain.
abstract final class NetworkPreferences {
  /// The network the user picked.
  static const String prefsKey = 'wrfcoin.network.v1';

  /// The network this install runs on until the user picks one. Decided once,
  /// on the first start of a version that knows about it.
  static const String assignedKey = 'wrfcoin.network.assigned.v1';

  /// Absent: not told about mainnet. [_known]: installed with mainnet on
  /// offer, so there is nothing to tell unless the default changes. [_seen]:
  /// told.
  static const String noticeKey = 'wrfcoin.network.mainnet_notice.v1';
  static const _known = 'known';
  static const _seen = 'seen';

  /// Reads the saved choice. Call before any client or signer is built.
  ///
  /// Without one, a new install gets the build default and keeps it. An
  /// install that was used before networks could be chosen was on testnet, so
  /// it stays there, whatever the build default is.
  static Future<NetworkProfile> load({
    SharedPreferences? prefs,
    Future<bool> Function() hasWallet = _walletSaved,
  }) async {
    final p = prefs ?? await SharedPreferences.getInstance();
    final saved = p.getString(prefsKey);
    if (saved != null) return AppNetwork.activate(saved);

    final assigned = p.getString(assignedKey);
    if (assigned != null) return AppNetwork.activate(assigned);

    final upgraded = await _usedBefore(p, hasWallet);
    final profile = AppNetwork.activate(
      upgraded ? WrfNetwork.testnet.name : null,
    );
    await p.setString(assignedKey, profile.network.name);
    if (!upgraded && _mainnetOffered) await p.setString(noticeKey, _known);
    return profile;
  }

  static bool get _mainnetOffered =>
      AppNetwork.catalog.selectable.any((profile) => profile.isMainnet);

  /// Every earlier version saved something on its first start. A wallet can
  /// outlive the settings (the iOS keychain survives a reinstall). When that
  /// cannot be read, assume the app was used: the user is told and can switch.
  static Future<bool> _usedBefore(
    SharedPreferences prefs,
    Future<bool> Function() hasWallet,
  ) async {
    if (prefs.getKeys().isNotEmpty) return true;
    try {
      return await hasWallet();
    } catch (_) {
      return true;
    }
  }

  static Future<bool> _walletSaved() async =>
      await const WalletSecureStorage().getWalletAddress() != null;

  /// Whether to tell the user, once, that mainnet exists and that they are
  /// still on testnet. Never for someone who picked a network themselves.
  static bool mainnetNoticePending(SharedPreferences prefs) {
    if (AppNetwork.active.isMainnet || !_mainnetOffered) return false;
    if (prefs.getString(prefsKey) != null) return false;
    if (prefs.getString(assignedKey) == null) return false;
    return switch (prefs.getString(noticeKey)) {
      null => true,
      _known => AppNetwork.catalog.defaultNetwork == WrfNetwork.mainnet,
      _ => false,
    };
  }

  static Future<void> markMainnetNoticeSeen(SharedPreferences prefs) =>
      prefs.setString(noticeKey, _seen);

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
