/// Notices for the post-quantum account upgrade (`pq_hybrid_sig_v1`).
///
/// Before upgrading, every account is also asked to finish its send-allowlist
/// changes and to withdraw any node bond ([pqUpgradeAllowlistNotice],
/// [pqUpgradeNodeBondNotice]); `submitTaggedKeyUpgrade` refuses unless the
/// caller confirms both (`allowlistAcknowledged`, `nodeBondAcknowledged`).
///
/// Managing a weather station with an upgraded account is coming in a later
/// release, so the app does not offer the upgrade to an account that owns a
/// station, or when that could not be checked. `WalletRemoteDataSource.
/// submitTaggedKeyUpgrade` refuses unless the caller confirms the check
/// (`stationOwnerAcknowledged: true`).
library;

import '../../../core/errors/failures.dart';

/// Plain-language refusal when the owner-upgrade guard blocks a wallet that
/// owns a station or is named on a pending recovery.
const String pqUpgradeGuardOwnerError =
    'This wallet cannot upgrade to post-quantum signing yet because it owns a '
    'weather station or is named on a pending station recovery. Nothing was '
    'changed; keep using this wallet as it is.';

/// Plain-language refusal when a station or pending recovery targets an
/// already-upgraded wallet.
const String pqUpgradeGuardRecipientError =
    'This wallet has already upgraded to post-quantum signing, so it cannot '
    'receive a weather station or pending recovery right now. Use a wallet '
    'that has not upgraded yet.';

/// Definite node refusal codes for a `TaggedKeyUpgrade` submission.
/// Only these codes prove the upgrade was NOT applied; never clear the local
/// fallback deny marker on lost replies, timeouts, 429, or 5xx responses.
const Set<String> definitePqUpgradeRefusalCodes = <String>{
  'TAGGED_KEY_UPGRADE_STATION_OWNER',
  'SP_STATION_OWNER_UPGRADE_REFUSED',
  'SP_TAGGED_KEY_UPGRADE_INACTIVE',
  'SP_TAGGED_KEY_UPGRADE_PAYLOAD_INVALID',
  'SP_TAGGED_KEY_UPGRADE_AUTHORIZATION',
  'SP_STATION_UPGRADED_RECIPIENT',
};

/// Returns true only when [error] is a typed [PqUpgradeRefusalFailure]
/// produced by the upgrade POST itself with HTTP 409 or 422 and an allowlisted
/// structured node refusal code. Never matches preflight GETs, null status,
/// 408, 429, 5xx, timeouts, lost replies, or message prose.
bool isDefinitePqUpgradeRefusal(Object error) {
  if (error is! PqUpgradeRefusalFailure) return false;
  final status = error.statusCode;
  final code = error.code;
  if (status != 409 && status != 422) return false;
  return code != null && definitePqUpgradeRefusalCodes.contains(code);
}

/// Maps a known structured upgrade POST refusal code to plain language.
/// Never echoes raw node error codes.
String mapPqUpgradeRefusalCode(String code) {
  if (code == 'TAGGED_KEY_UPGRADE_STATION_OWNER' ||
      code == 'SP_STATION_OWNER_UPGRADE_REFUSED') {
    return pqUpgradeGuardOwnerError;
  }
  if (code == 'SP_STATION_UPGRADED_RECIPIENT') {
    return pqUpgradeGuardRecipientError;
  }
  return 'The network refused this post-quantum upgrade. Nothing was changed.';
}

/// Returns a display-safe [Failure]. Only a typed [PqUpgradeRefusalFailure]
/// (from a confirmed 409/422 upgrade POST refusal) produces "Nothing was
/// changed" wording; all other failures pass through unchanged so uncertain
/// outcomes never claim nothing changed.
Failure mapPqUpgradeFailure(Object error) {
  if (isDefinitePqUpgradeRefusal(error)) {
    final refusal = error as PqUpgradeRefusalFailure;
    return ValidationFailure(mapPqUpgradeRefusalCode(refusal.code!));
  }
  return error is Failure
      ? error
      : const ServerFailure('Unable to upgrade this wallet.');
}

/// Title of the notice saying what the upgrade does, shown to every account.
const String pqUpgradeWhatItDoesTitle = 'What the upgrade does';

/// Shown to every account before upgrading.
const String pqUpgradeWhatItDoesNotice =
    'Every transfer will need two signatures, Ed25519 and ML-DSA. Both keys '
    'come from your one recovery phrase, so this is not a second way to '
    'recover the wallet, and anyone who has the phrase can still spend from '
    'it. The upgrade cannot be undone.';

/// Shown to every account before upgrading.
const String pqUpgradeStationNotice =
    'Station owners, please wait. Managing a weather station (transfer, relay '
    'key, recovery) with an upgraded account is coming in a later release. If '
    'this account owns a station, wait for that release before upgrading.';

/// Title shown when the account is known to own a station.
const String pqUpgradeStationOwnerTitle = 'You own a station — please wait';

/// Shown instead of the upgrade when the account is known to own a station.
const String pqUpgradeStationOwnerNotice =
    'This account owns a weather station. Managing stations (transfer, relay '
    'key, recovery) with an upgraded account is coming in a later release, so '
    'the upgrade is not offered to this account yet. Your wallet and station '
    'keep working as they do now.';

/// Title shown when the app could not check for a station.
const String pqUpgradeStationUnknownTitle = 'We could not check for a station';

/// Shown instead of the upgrade when the app could not check whether the
/// account owns a station.
const String pqUpgradeStationUnknownNotice =
    'The upgrade is not offered until the app can check whether this account '
    'owns a weather station. Managing stations with an upgraded account is '
    'coming in a later release. Make sure you are online and signed in on the '
    'Wallet tab, then check again. Your wallet keeps working as it does now.';

/// Shown while the station check runs.
const String pqUpgradeStationCheckingNotice =
    'Checking whether this account owns a weather station…';

/// Title of the send-allowlist notice, shown to every account.
const String pqUpgradeAllowlistTitle =
    'Finish your on-chain allowlist changes first';

/// Shown to every account before upgrading. An upgraded account cannot change
/// its existing on-chain send allowlist yet. This is the chain's allowlist
/// (set on wrfcoin.com), not the app-level one in `send_allowlist.dart`.
const String pqUpgradeAllowlistNotice =
    'After the upgrade you cannot change this account\'s on-chain send '
    'allowlist (set on wrfcoin.com) yet. Add or remove any addresses there, '
    'and let any waiting changes take effect, before you upgrade.';

/// The tick confirming the allowlist notice.
const String pqUpgradeAllowlistConfirmLabel =
    'My on-chain allowlist changes are finished.';

/// Title of the node-bond notice, shown to every account.
const String pqUpgradeNodeBondTitle = 'Withdraw any node bond first';

/// Shown to every account before upgrading. The upgrade is refused while the
/// account owns a node bond.
const String pqUpgradeNodeBondNotice =
    'An account that owns a node bond cannot be upgraded. If this account '
    'bonded a node, withdraw that bond first, then upgrade.';

/// The tick confirming the node-bond notice.
const String pqUpgradeNodeBondConfirmLabel =
    'This account has no node bond, or I have withdrawn it.';
