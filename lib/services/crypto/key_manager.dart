import 'package:flutter/foundation.dart' show kIsWeb, debugPrint;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'dart:async';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../../core/network/app_network.dart';
import '../auth/biometric_service.dart';
import '../auth/login_attempt_guard.dart';

/// Saving a new or imported wallet on this phone failed part way. The
/// wallet slots were put back as they were before the save (a wallet that
/// was there is still there), as far as the store allowed. A half-restored
/// wallet never gets its address back, so the app never shows a wallet that
/// cannot sign. [message] is safe to show to the user.
class WalletSaveFailure implements Exception {
  const WalletSaveFailure(this.cause);

  final Object cause;

  String get message =>
      'The wallet could not be saved on this phone, so nothing changed. '
      'Try again. Your recovery words still work.';

  @override
  String toString() => 'WalletSaveFailure: $cause';
}

final keyManagerProvider = Provider<KeyManager>((ref) {
  return KeyManager(
    biometric: ref.read(biometricServiceProvider),
    storage: ref.read(keyValueStorageProvider),
  );
});

final keyValueStorageProvider = Provider<KeyValueStorage>((ref) {
  return const SecureKeyValueStorage();
});

/// Opaque reservation handle scoping a classical-fallback hold release to the
/// original network, account, and attempt.
class ClassicalFallbackReservation {
  final String key;
  final String address;
  final int attempt;
  final bool hadPriorHold;

  const ClassicalFallbackReservation._({
    required this.key,
    required this.address,
    required this.attempt,
    required this.hadPriorHold,
  });
}

class KeyManager {
  final BiometricService _biometric;
  final KeyValueStorage _storage;

  final KeyValueStorage _guardStorage;

  /// [loginGuardStorage] holds the login-attempt guard (mobile#313). In
  /// production it is its own secure-storage namespace, so an Emergency
  /// Wipe of [storage] never touches it: there is no read-and-restore step
  /// that could fail open or be interrupted. A test fake [storage] without
  /// an explicit guard storage shares the fake.
  KeyManager({
    required this._biometric,
    KeyValueStorage? storage,
    KeyValueStorage? loginGuardStorage,
  }) : _storage = storage ?? const SecureKeyValueStorage(),
       _guardStorage =
           loginGuardStorage ??
           (storage == null || storage is SecureKeyValueStorage
               ? const SecureKeyValueStorage.loginGuard()
               : storage);

  /// Whether the platform provides encrypted key storage.
  /// On web, flutter_secure_storage falls back to unencrypted SharedPreferences.
  static bool get isSecurePlatform => !kIsWeb;

  static const _mnemonicKey = 'wrf_mnemonic';
  static const _privateKeyKey = 'wrf_private_key';
  static const _addressKey = 'wrf_address';
  static const _keySchemeKey = 'wrf_key_scheme';
  static const _loginPrivateKeyKey = 'wrf_login_private_key';
  static const _loginAddressKey = 'wrf_login_address';
  static const canonicalKeyScheme = 'ed25519-slip10';
  static const legacyKeyScheme = 'legacy-secp256k1-sha256';
  static const _jwtBaseKey = 'wrf_jwt';
  static const _refreshTokenBaseKey = 'wrf_refresh_token';
  static const _jwtExpiresAtBaseKey = 'wrf_jwt_expires_at';
  static const _authWalletSchemeBaseKey = 'wrf_auth_wallet_scheme';

  /// A session belongs to the server that issued it, so each network has its
  /// own. Testnet keeps the original keys: a session saved by an earlier
  /// version is a testnet session.
  static String get _jwtKey => AppNetwork.scopedKey(_jwtBaseKey);
  static String get _refreshTokenKey =>
      AppNetwork.scopedKey(_refreshTokenBaseKey);
  static String get _jwtExpiresAtKey =>
      AppNetwork.scopedKey(_jwtExpiresAtBaseKey);
  static String get _authWalletSchemeKey =>
      AppNetwork.scopedKey(_authWalletSchemeBaseKey);

  /// Every network's session keys, for changes of wallet.
  static final List<String> _allSessionKeys = [
    for (final key in const [
      _jwtBaseKey,
      _refreshTokenBaseKey,
      _jwtExpiresAtBaseKey,
      _authWalletSchemeBaseKey,
    ]) ...[key, AppNetwork.mainnetKey(key)],
  ];

  /// Marks an auth session minted by ed25519 wallet login (backend#1208),
  /// whose JWT `sub` is the chain address.
  static const ed25519AuthScheme = 'ed25519';

  // Rate limiting: track failed auth attempts
  int _failedAttempts = 0;
  DateTime? _lockoutUntil;
  static const _maxAttempts = 5;
  static const _lockoutDuration = Duration(minutes: 2);

  /// A wallet is there when its address and its private key both are. The
  /// scheme marker is not required: installs that predate it are legacy
  /// receive-only wallets ([getKeyScheme]).
  Future<bool> hasWallet() async {
    final address = await _storage.read(key: _addressKey);
    if (address == null) return false;
    return await _storage.read(key: _privateKeyKey) != null;
  }

  Future<void> storeKeys({
    required String mnemonic,
    required String privateKey,
    required String address,
    String keyScheme = canonicalKeyScheme,
    String? loginPrivateKey,
    String? loginAddress,
  }) async {
    if (kIsWeb) {
      debugPrint(
        'WARNING: Keys stored in unencrypted web storage. '
        'Use a native build for production wallets.',
      );
    }
    // One slot at a time, the address last: it is what marks a wallet as
    // there. A write that fails part way leaves no address, so the app asks
    // for the wallet again instead of showing one that cannot sign. (The
    // phrase was shown and checked before this runs, so nothing is lost.)
    // Create and import can run while another wallet is stored (the routes
    // are reachable directly), so the old values are kept to put back.
    final walletKeys = [
      _mnemonicKey,
      _privateKeyKey,
      _keySchemeKey,
      _loginPrivateKeyKey,
      _loginAddressKey,
      ..._allSessionKeys,
    ];
    final previous = {
      for (final key in [...walletKeys, _addressKey])
        key: await _storage.read(key: key),
    };
    // If clearing the old address fails, nothing has changed yet.
    await _storage.write(key: _addressKey, value: null);
    final slots = <(String, String?)>[
      (_mnemonicKey, mnemonic),
      (_privateKeyKey, privateKey),
      (_keySchemeKey, keyScheme),
      (_loginPrivateKeyKey, loginPrivateKey ?? privateKey),
      (_loginAddressKey, loginAddress ?? address),
      // The old wallet's sessions end on both networks.
      for (final key in _allSessionKeys) (key, null),
      (_addressKey, address),
    ];
    try {
      for (final (key, value) in slots) {
        await _storage.write(key: key, value: value);
      }
    } catch (error) {
      // Put every slot back as it was: an old wallet stays usable, and with
      // no old wallet the new one's secrets are cleared. The address goes
      // first (cleared) and last (restored), and only when every other slot
      // came back, so a mix of old and new keys is never shown as a wallet.
      var restored = true;
      try {
        await _storage.write(key: _addressKey, value: null);
      } catch (_) {
        restored = false;
      }
      for (final key in walletKeys) {
        try {
          await _storage.write(key: key, value: previous[key]);
        } catch (_) {
          // A write that failed may not have changed the slot at all.
          if (!await _holds(key, previous[key])) restored = false;
        }
      }
      if (restored && previous[_addressKey] != null) {
        try {
          await _storage.write(key: _addressKey, value: previous[_addressKey]);
        } catch (_) {}
      }
      throw WalletSaveFailure(error);
    }
    // Creating or importing a wallet is an explicit user action: it
    // releases an automatic-login hold (mobile#313), but keeps the attempt
    // ledger, because the backend's login budget is per IP.
    await LoginAttemptGuard.releaseForNewWallet(
      read: readLoginGuardState,
      write: writeLoginGuardState,
    );
  }

  Future<bool> _holds(String key, String? value) async {
    try {
      return await _storage.read(key: key) == value;
    } catch (_) {
      return false;
    }
  }

  /// Persisted login-guard state (mobile#313), in its own storage namespace.
  Future<String?> readLoginGuardState() {
    return _guardStorage.read(key: LoginAttemptGuard.storageKey);
  }

  Future<void> writeLoginGuardState(String value) {
    return _guardStorage.write(key: LoginAttemptGuard.storageKey, value: value);
  }

  Future<String?> getAddress() async {
    return _storage.read(key: _addressKey);
  }

  Future<String?> getLoginAddress() async {
    return await _storage.read(key: _loginAddressKey) ?? getAddress();
  }

  Future<String?> getLoginPrivateKey() async {
    if (!await _authenticateForKeyAccess('login_private_key')) return null;
    return await _storage.read(key: _loginPrivateKeyKey) ??
        _storage.read(key: _privateKeyKey);
  }

  /// Existing installs predate the scheme marker and remain receive-only.
  Future<String> getKeyScheme() async {
    return await _storage.read(key: _keySchemeKey) ?? legacyKeyScheme;
  }

  Future<bool> canSignTransactions() async {
    return await getKeyScheme() == canonicalKeyScheme;
  }

  /// This wallet's own known non-spendable alias: a stored login address that
  /// differs from the canonical chain address of a canonical wallet. Null when
  /// nothing is positively known. Never inferred from address text.
  Future<String?> getOwnLegacyAlias() async {
    if (!await canSignTransactions()) return null;
    final address = await getAddress();
    final login = await _storage.read(key: _loginAddressKey);
    if (address == null || login == null || login.isEmpty) return null;
    return login.toLowerCase() == address.toLowerCase() ? null : login;
  }

  final _fallbackLocks = <String, Future<void>>{};
  final _fallbackBlocked = <String>{};
  final _permanentUpgrade = <String>{};
  final _latestFallbackAttempt = <String, int>{};
  final _pendingAttempts = <String, int>{};
  int _fallbackAttemptSeq = 0;

  String _signingHistoryKey(String address) {
    final network = AppNetwork.active;
    return 'wrf_signing_v1:${network.networkId}:${network.chainId}:${address.trim().toLowerCase()}';
  }

  Future<T> _withFallbackLock<T>(String key, Future<T> Function() action) {
    final prev = _fallbackLocks[key];
    final next = Completer<void>();
    _fallbackLocks[key] = next.future;
    return () async {
      if (prev != null) {
        await prev;
      }
      try {
        return await action();
      } finally {
        next.complete();
        if (identical(_fallbackLocks[key], next.future)) {
          _fallbackLocks.remove(key);
        }
      }
    }();
  }

  /// Independent markers keep a late classical response from undoing an
  /// upgrade. Serialized per (network, account) with reserve, clear, and
  /// delete. No secret, public key or server response is persisted here.
  Future<void> recordSigningMode(
    String address, {
    required bool classical,
  }) {
    final key = _signingHistoryKey(address);
    if (!classical) {
      // Mark permanently upgraded synchronously before waiting on the lock so
      // an in-flight clear cannot race past this observation.
      _permanentUpgrade.add(key);
      _fallbackBlocked.add(key);
    }
    return _withFallbackLock(key, () async {
      try {
        if (!classical) {
          await _storage.write(key: '$key:upgrade', value: 'upgraded');
        } else if (await _storage.read(key: key) == null) {
          await _storage.write(key: key, value: 'classical');
        }
      } catch (_) {
        // A live response still works. Never use uncertain local evidence.
        _fallbackBlocked.add(key);
        if (!classical) _permanentUpgrade.add(key);
      }
    });
  }

  /// Reserve before submitting an upgrade, including when the reply is lost.
  /// Claims the attempt synchronously before any await and serializes storage
  /// work per (network, account).
  Future<ClassicalFallbackReservation> reserveClassicalFallback(
    String address,
  ) {
    final key = _signingHistoryKey(address);
    final attempt = ++_fallbackAttemptSeq;
    final hadPendingBeforeClaim = (_pendingAttempts[key] ?? 0) > 0;
    _pendingAttempts[key] = (_pendingAttempts[key] ?? 0) + 1;
    _latestFallbackAttempt[key] = attempt;
    _fallbackBlocked.add(key);
    return _withFallbackLock(key, () async {
      String? priorMarker;
      var priorUnreadable = false;
      try {
        priorMarker = await _storage.read(key: '$key:upgrade');
      } catch (_) {
        priorUnreadable = true;
      }
      final hadPriorHold =
          hadPendingBeforeClaim ||
          priorUnreadable ||
          priorMarker != null ||
          _permanentUpgrade.contains(key);
      try {
        await _storage.write(
          key: '$key:upgrade',
          value: _permanentUpgrade.contains(key) || priorMarker == 'upgraded'
              ? 'upgraded'
              : 'seen',
        );
      } catch (_) {
        // If the deny marker failed, invalidate any previous positive evidence.
        await _storage.write(key: key, value: null);
        rethrow;
      }
      return ClassicalFallbackReservation._(
        key: key,
        address: address,
        attempt: attempt,
        hadPriorHold: hadPriorHold,
      );
    });
  }

  /// Reserve before submitting an upgrade without returning a release handle.
  Future<void> blockClassicalFallback(String address) async {
    await reserveClassicalFallback(address);
  }

  /// Clears the local upgrade deny marker ONLY for the exact reservation
  /// (same network, account, and latest attempt) when no prior hold,
  /// pending sibling attempt, or observed upgrade exists. Deletes the durable
  /// marker inside the per-key lock before clearing the in-memory block.
  Future<bool> clearClassicalFallbackBlockOnDefiniteRefusal(
    ClassicalFallbackReservation reservation,
  ) {
    final key = reservation.key;
    return _withFallbackLock(key, () async {
      if (reservation.hadPriorHold) return false;
      if (_signingHistoryKey(reservation.address) != key) return false;
      if (_latestFallbackAttempt[key] != reservation.attempt) return false;
      if (_permanentUpgrade.contains(key)) return false;
      String? marker;
      try {
        marker = await _storage.read(key: '$key:upgrade');
      } catch (_) {
        return false;
      }
      if (marker != 'seen') return false;
      if (_signingHistoryKey(reservation.address) != key) return false;
      if (_latestFallbackAttempt[key] != reservation.attempt) return false;
      if (_permanentUpgrade.contains(key)) return false;
      try {
        await _storage.write(key: '$key:upgrade', value: null);
      } catch (_) {
        return false;
      }
      // If an upgrade observation or newer attempt raced in during the async
      // delete, re-persist the durable hold before releasing the lock.
      if (_permanentUpgrade.contains(key)) {
        try {
          await _storage.write(key: '$key:upgrade', value: 'upgraded');
        } catch (_) {}
        return false;
      }
      if (_latestFallbackAttempt[key] != reservation.attempt ||
          _signingHistoryKey(reservation.address) != key) {
        try {
          await _storage.write(key: '$key:upgrade', value: 'seen');
        } catch (_) {}
        return false;
      }
      _fallbackBlocked.remove(key);
      _pendingAttempts[key] = 0;
      return true;
    });
  }

  Future<bool> permitsClassicalFallback(String address) async {
    final key = _signingHistoryKey(address);
    try {
      return await _storage.read(key: key) == 'classical' &&
          await _storage.read(key: '$key:upgrade') == null &&
          !_fallbackBlocked.contains(key) &&
          _signingHistoryKey(address) == key;
    } catch (_) {
      return false;
    }
  }

  /// Returns the private key after biometric authentication.
  /// Returns null if authentication fails or the user is locked out.
  Future<String?> getPrivateKey() async {
    if (!await _authenticateForKeyAccess('private_key')) return null;
    return _storage.read(key: _privateKeyKey);
  }

  /// Returns the mnemonic after biometric authentication.
  /// Returns null if authentication fails or the user is locked out.
  Future<String?> getMnemonic() async {
    if (!await _authenticateForKeyAccess('mnemonic')) return null;
    return _storage.read(key: _mnemonicKey);
  }

  /// Emergency Wipe: deletes every wallet and session key. The login-attempt
  /// ledger lives in a separate namespace and is not touched, so wipe +
  /// re-import cannot reset the login cap or a 429 lock (mobile#313).
  Future<void> deleteAll() async {
    while (_fallbackLocks.isNotEmpty) {
      await Future.wait(List<Future<void>>.of(_fallbackLocks.values));
    }
    _fallbackBlocked.clear();
    _permanentUpgrade.clear();
    _latestFallbackAttempt.clear();
    _pendingAttempts.clear();
    await _storage.deleteAll();
  }

  Future<void> storeAuthSession({
    required String jwt,
    String? refreshToken,
    required int expiresInSeconds,
    String? walletScheme,
  }) async {
    final expiresAt = DateTime.now()
        .toUtc()
        .add(Duration(seconds: expiresInSeconds))
        .millisecondsSinceEpoch
        .toString();

    await Future.wait([
      _storage.write(key: _jwtKey, value: jwt),
      _storage.write(key: _jwtExpiresAtKey, value: expiresAt),
      _storage.write(key: _authWalletSchemeKey, value: walletScheme),
      if (refreshToken != null)
        _storage.write(key: _refreshTokenKey, value: refreshToken),
    ]);
  }

  /// Whether any access or refresh token is stored.
  Future<bool> hasAuthSession() async {
    final jwt = await _storage.read(key: _jwtKey);
    final refresh = await _storage.read(key: _refreshTokenKey);
    return (jwt != null && jwt.isNotEmpty) ||
        (refresh != null && refresh.isNotEmpty);
  }

  /// Login scheme of the stored auth session, or null for an EVM session.
  Future<String?> getAuthWalletScheme() async {
    return _storage.read(key: _authWalletSchemeKey);
  }

  Future<String?> getAuthToken() async {
    final token = await _storage.read(key: _jwtKey);
    if (token == null || token.isEmpty) return null;

    final expiryRaw = await _storage.read(key: _jwtExpiresAtKey);
    if (expiryRaw == null) return token;

    final expiryMs = int.tryParse(expiryRaw);
    if (expiryMs == null) return token;

    // Consider tokens expired 30s early to avoid edge races. Only the access
    // token is dropped: the refresh token is what renews it without a new
    // wallet login (mobile#314).
    final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    if (nowMs >= (expiryMs - 30000)) {
      await clearAccessToken();
      return null;
    }

    return token;
  }

  Future<String?> getRefreshToken() async {
    return _storage.read(key: _refreshTokenKey);
  }

  Future<void> clearAccessToken() async {
    await Future.wait([
      _storage.write(key: _jwtKey, value: null),
      _storage.write(key: _jwtExpiresAtKey, value: null),
    ]);
  }

  Future<void> clearAuthSession() async {
    await Future.wait([
      _storage.write(key: _jwtKey, value: null),
      _storage.write(key: _refreshTokenKey, value: null),
      _storage.write(key: _jwtExpiresAtKey, value: null),
      _storage.write(key: _authWalletSchemeKey, value: null),
    ]);
  }

  /// Mask address for display: show first 6 + last 4 chars
  static String maskAddress(String address) {
    if (address.length <= 10) return address;
    return '${address.substring(0, 6)}...${address.substring(address.length - 4)}';
  }

  /// Whether the user is currently locked out from key access.
  bool get isLockedOut {
    if (_lockoutUntil == null) return false;
    if (DateTime.now().isAfter(_lockoutUntil!)) {
      _lockoutUntil = null;
      _failedAttempts = 0;
      return false;
    }
    return true;
  }

  /// Remaining lockout duration, or null if not locked out.
  Duration? get lockoutRemaining {
    if (!isLockedOut) return null;
    return _lockoutUntil!.difference(DateTime.now());
  }

  /// Gate key access behind biometric auth with rate limiting.
  Future<bool> _authenticateForKeyAccess(String keyType) async {
    if (isLockedOut) {
      debugPrint(
        '[KEY_AUDIT] Access denied ($keyType): locked out until $_lockoutUntil',
      );
      return false;
    }

    final authenticated = await _biometric.authenticate(
      reason: 'Authenticate to access wallet keys',
    );

    if (authenticated) {
      _failedAttempts = 0;
      debugPrint('[KEY_AUDIT] Access granted ($keyType)');
      return true;
    }

    _failedAttempts++;
    debugPrint(
      '[KEY_AUDIT] Access denied ($keyType): '
      'failed attempt $_failedAttempts/$_maxAttempts',
    );

    if (_failedAttempts >= _maxAttempts) {
      _lockoutUntil = DateTime.now().add(_lockoutDuration);
      debugPrint('[KEY_AUDIT] Lockout activated until $_lockoutUntil');
    }

    return false;
  }
}

abstract class KeyValueStorage {
  Future<void> write({required String key, String? value});

  Future<String?> read({required String key});

  Future<void> deleteAll();
}

class SecureKeyValueStorage implements KeyValueStorage {
  final FlutterSecureStorage _storage;

  const SecureKeyValueStorage()
    : _storage = const FlutterSecureStorage(
        aOptions: AndroidOptions(resetOnError: true),
        iOptions: IOSOptions(
          accessibility: KeychainAccessibility.first_unlock_this_device,
          synchronizable: false,
        ),
      );

  /// The login-attempt guard's own namespace (mobile#313). It is separate from
  /// the wallet store, so the wallet store's `deleteAll` (Emergency Wipe)
  /// cannot remove it. `resetOnError` is off: an unreadable guard must fail
  /// closed, not be silently reset to an empty (permissive) ledger.
  const SecureKeyValueStorage.loginGuard()
    : _storage = const FlutterSecureStorage(
        aOptions: AndroidOptions(
          resetOnError: false,
          storageNamespace: 'wrfcoin_login_guard',
        ),
        iOptions: IOSOptions(
          accessibility: KeychainAccessibility.first_unlock_this_device,
          synchronizable: false,
          accountName: 'wrfcoin_login_guard',
        ),
      );

  /// The per-phone collect key's own namespace (design §11). Keystore-backed
  /// like the wallet store but with NO user-authentication requirement: the
  /// Workmanager isolate must read it with the app closed. It holds a key with
  /// no spending power. `resetOnError` is off so an unreadable store is
  /// reported (and a fresh key registered) instead of silently swapped.
  const SecureKeyValueStorage.collectKey()
    : _storage = const FlutterSecureStorage(
        aOptions: AndroidOptions(
          resetOnError: false,
          storageNamespace: 'wrfcoin_collect_key',
        ),
        iOptions: IOSOptions(
          accessibility: KeychainAccessibility.first_unlock_this_device,
          synchronizable: false,
          accountName: 'wrfcoin_collect_key',
        ),
      );

  @override
  Future<void> deleteAll() => _storage.deleteAll();

  @override
  Future<String?> read({required String key}) => _storage.read(key: key);

  @override
  Future<void> write({required String key, String? value}) {
    return _storage.write(key: key, value: value);
  }
}
