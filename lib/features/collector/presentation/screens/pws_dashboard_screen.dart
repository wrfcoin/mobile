import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/feature_flags/feature_flags.dart';
import '../../../../core/formatting/app_formatters.dart';
import '../../../../core/layout/responsive_layout.dart';
import '../../../../core/preferences/app_preferences.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/app_error_widget.dart';
import '../../../../core/widgets/shimmer_loading.dart';
import '../providers/public_stations_provider.dart';
import 'ambient_onboarding_screen.dart';
import 'public_station_screen.dart';

/// The network's public weather stations, as the server lists them. No
/// owner, position or reading is in this list; tapping a station opens it.
class PwsDashboardScreen extends ConsumerWidget {
  const PwsDashboardScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final flags = ref.watch(featureFlagsProvider);
    final stations = ref.watch(publicStationsProvider);
    void reload() => ref.invalidate(publicStationsProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Weather Stations'),
        actions: [
          if (flags.enablePwsAutoDiscovery)
            IconButton(
              tooltip: 'Connect Ambient station',
              icon: const Icon(Icons.add_link),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const AmbientOnboardingScreen(),
                ),
              ),
            ),
        ],
      ),
      body: stations.when(
        // Pulling keeps the old answer in view; Retry shows that it works.
        skipLoadingOnRefresh: stations.hasValue,
        loading: () => const Padding(
          padding: EdgeInsets.all(16),
          child: ShimmerList(count: 4, height: 72),
        ),
        error: (error, _) => AppErrorWidget(
          icon: Icons.cloud_off,
          title: error == stationReadsOff
              ? 'Stations not available'
              : 'Stations could not be read',
          message: stationFailure(error).message,
          onRetry: reload,
        ),
        data: (list) => list.stations.isEmpty
            ? AppErrorWidget(
                icon: Icons.router,
                title: 'No stations listed',
                message: 'The server listed no stations.',
                onRetry: reload,
                retryLabel: 'Check again',
              )
            : _StationList(list),
      ),
    );
  }
}

class _StationList extends ConsumerWidget {
  const _StationList(this.list);

  final PublicStationList list;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final stations = list.stations;
    final live = stations
        .where((s) => s.status == PublicStationStatus.live)
        .length;
    final count = stations.length == 1
        ? '1 station'
        : '${stations.length} stations';

    return RefreshIndicator(
      onRefresh: () => ref.refresh(publicStationsProvider.future),
      child: ResponsiveListView(
        physics: const AlwaysScrollableScrollPhysics(),
        maxContentWidth: 760,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Text(
              '${list.hasMore ? 'The first $count' : count}, $live live. '
              'Live means a reading in the last 15 minutes.',
              style: const TextStyle(color: AppColors.textSecondary),
            ),
          ),
          for (final station in stations) _StationTile(station),
        ],
      ),
    );
  }
}

class _StationTile extends ConsumerWidget {
  const _StationTile(this.station);

  final PublicStation station;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final preferences = ref.watch(appPreferencesProvider).preferences;
    final (label, color, icon) = switch (station.status) {
      PublicStationStatus.live => (
        'Live',
        AppColors.success,
        Icons.wifi_tethering,
      ),
      PublicStationStatus.offline => (
        'Offline',
        AppColors.warning,
        Icons.portable_wifi_off,
      ),
      PublicStationStatus.noReadings => (
        'No readings yet',
        AppColors.textSecondary,
        Icons.hourglass_empty,
      ),
      PublicStationStatus.unknown => (
        'Status unknown',
        AppColors.textSecondary,
        Icons.help_outline,
      ),
    };
    final last = station.lastReadingAt;

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: ListTile(
        leading: Icon(icon, color: color),
        title: Text(station.name),
        subtitle: Text(
          last == null
              ? label
              : '$label · last reading ${AppFormatters.formatDateTime(context, preferences, last)}',
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) =>
                PublicStationScreen(alias: station.alias, name: station.name),
          ),
        ),
      ),
    );
  }
}
