/// Notice for the post-quantum account upgrade (`pq_hybrid_sig_v1`).
///
/// Managing a weather station with an upgraded account is coming in a later
/// release, so station owners are asked to wait. Any screen that offers the
/// upgrade must show these texts, and `WalletRemoteDataSource.
/// submitTaggedKeyUpgrade` refuses unless the caller confirms it did
/// (`stationOwnerAcknowledged: true`). Same wording as the website's upgrade
/// card.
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

/// The extra confirmation a station owner ticks before upgrading.
const String pqUpgradeStationConfirmLabel =
    'I understand that managing my station with an upgraded account is coming '
    'in a later release, and I still want to upgrade now.';
