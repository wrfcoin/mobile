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

/// Plain-language refusal when the owner-upgrade guard blocks a wallet and
/// this submission proved the local fallback hold was released.
const String pqUpgradeGuardOwnerError =
    'This wallet cannot upgrade to post-quantum signing yet because it owns a '
    'weather station or is named on a pending station recovery. Nothing was '
    'changed; keep using this wallet as it is.';

/// Plain-language refusal when this request was refused with 409, but an
/// earlier upgrade request is still unanswered so the hold stays active.
const String pqUpgradeGuardOwnerHoldRetainedError =
    'This upgrade request was refused because this wallet owns a weather '
    'station or is named on a pending station recovery, but an earlier upgrade '
    'request is still unanswered, so this wallet stays paused for normal '
    'sending.';

/// Plain-language wording when an owner-upgrade refusal does not release the
/// local fallback hold (no "Nothing was changed" claim).
const String pqUpgradeGuardOwnerNoReleaseError =
    'This wallet cannot upgrade to post-quantum signing yet because it owns a '
    'weather station or is named on a pending station recovery.';

/// Plain-language refusal when a station or pending recovery targets an
/// already-upgraded wallet.
const String pqUpgradeGuardRecipientError =
    'The receiving wallet has already upgraded to post-quantum signing, so it '
    'cannot receive a weather station or pending recovery right now. Use a '
    'receiving wallet that has not upgraded yet.';

/// The only verified upgrade POST refusal code/status pair that releases the
/// local classical-fallback deny marker: HTTP 409 with `ok: false` and nested
/// `error.code == 'TAGGED_KEY_UPGRADE_STATION_OWNER'`.
const String definitePqUpgradeRefusalCode = 'TAGGED_KEY_UPGRADE_STATION_OWNER';

/// Returns true only when [error] is a typed [PqUpgradeRefusalFailure]
/// produced by the upgrade POST itself with HTTP 409 and nested
/// `error.code == 'TAGGED_KEY_UPGRADE_STATION_OWNER'`.
bool isDefinitePqUpgradeRefusal(Object error) {
  return error is PqUpgradeRefusalFailure &&
      error.statusCode == 409 &&
      error.code == definitePqUpgradeRefusalCode;
}

/// Maps a known structured upgrade POST refusal code to plain language.
/// Never echoes raw node error codes.
String mapPqUpgradeRefusalCode(String code, {bool holdReleased = false}) {
  if (code == definitePqUpgradeRefusalCode) {
    return holdReleased
        ? pqUpgradeGuardOwnerError
        : pqUpgradeGuardOwnerHoldRetainedError;
  }
  if (code == 'SP_STATION_OWNER_UPGRADE_REFUSED') {
    return pqUpgradeGuardOwnerNoReleaseError;
  }
  if (code == 'SP_STATION_UPGRADED_RECIPIENT') {
    return pqUpgradeGuardRecipientError;
  }
  return 'The network refused this post-quantum upgrade.';
}

/// Returns a display-safe [Failure]. Only a confirmed 409
/// `TAGGED_KEY_UPGRADE_STATION_OWNER` refusal whose hold was actually released
/// claims "Nothing was changed". When the refusal happened while an earlier
/// hold stayed active, explains that this wallet stays paused for normal
/// sending. Non-release codes may receive plain wording without claiming
/// nothing changed.
Failure mapPqUpgradeFailure(Object error, {bool holdReleased = false}) {
  if (isDefinitePqUpgradeRefusal(error)) {
    return ValidationFailure(
      holdReleased
          ? pqUpgradeGuardOwnerError
          : pqUpgradeGuardOwnerHoldRetainedError,
    );
  }
  if (error is ServerFailure) {
    if (error.code == 'SP_STATION_OWNER_UPGRADE_REFUSED') {
      return const ValidationFailure(pqUpgradeGuardOwnerNoReleaseError);
    }
    if (error.code == 'SP_STATION_UPGRADED_RECIPIENT') {
      return const ValidationFailure(pqUpgradeGuardRecipientError);
    }
    return error;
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
