/// Notices for the post-quantum account upgrade (`pq_hybrid_sig_v1`).
///
/// Before upgrading, every account is also asked to finish its send-allowlist
/// changes and to withdraw any node bond ([pqUpgradeAllowlistNotice],
/// [pqUpgradeNodeBondNotice]); `submitTaggedKeyUpgrade` refuses unless the
/// caller confirms both (`allowlistAcknowledged`, `nodeBondAcknowledged`).
///
/// Managing a weather station with an upgraded account is coming in a later
/// release, so station owners are asked to wait. Any screen that offers the
/// upgrade must show these texts, and `WalletRemoteDataSource.
/// submitTaggedKeyUpgrade` refuses unless the caller confirms it did
/// (`stationOwnerAcknowledged: true`). The station texts use the same wording
/// as the website's upgrade card.
library;

/// Shown to every account before upgrading.
const String pqUpgradeStationNotice =
    'Station owners, please wait. Managing a weather station (transfer, relay '
    'key, recovery) with an upgraded account is coming in a later release. If '
    'this account owns a station, wait for that release before upgrading.';

/// Title shown when the account is known to own a station.
const String pqUpgradeStationOwnerTitle = 'You own a station — please wait';

/// Shown when the account is known to own a station.
const String pqUpgradeStationOwnerNotice =
    'This account owns a weather station. Managing stations (transfer, relay '
    'key, recovery) with an upgraded account is coming in a later release, so '
    'we recommend waiting before you upgrade.';

/// Shown when the app could not check whether the account owns a station:
/// the same extra confirmation applies. Same wording as the website.
const String pqUpgradeStationUnknownNotice =
    'We could not check whether this account owns a weather station. If it '
    'does, please wait: managing stations with an upgraded account is coming '
    'in a later release.';

/// The extra confirmation a station owner ticks before upgrading.
const String pqUpgradeStationConfirmLabel =
    'I understand that managing my station with an upgraded account is coming '
    'in a later release, and I still want to upgrade now.';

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
