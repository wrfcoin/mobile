import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/formatting/app_formatters.dart';
import '../../../../core/layout/responsive_layout.dart';
import '../../../../core/preferences/app_preferences.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/app_error_widget.dart';
import '../../../calibration/presentation/station_calibration_card.dart';
import '../providers/public_stations_provider.dart';

/// One public station, by its alias: its newest readings and its calibration.
class PublicStationScreen extends ConsumerWidget {
  const PublicStationScreen({super.key, required this.alias, this.name});

  final String alias;

  /// From the list. The station's own answer has no name.
  final String? name;

  /// How many readings before the newest one are shown.
  static const earlierReadings = 10;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final readings = ref.watch(publicStationReadingsProvider(alias));
    void reload() => ref.invalidate(publicStationReadingsProvider(alias));

    return Scaffold(
      appBar: AppBar(title: Text(name ?? 'Weather station')),
      body: readings.when(
        // Pulling keeps the old answer in view; Retry shows that it works.
        skipLoadingOnRefresh: readings.hasValue,
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => error is UnknownStation
            ? const AppErrorWidget(
                icon: Icons.search_off,
                title: 'Station not found',
                message: 'The server knows no station with this id.',
              )
            : AppErrorWidget(
                icon: Icons.cloud_off,
                title: error == stationReadsOff
                    ? 'Readings not available'
                    : 'Readings could not be read',
                message: stationFailure(error).message,
                onRetry: reload,
              ),
        data: (rows) => RefreshIndicator(
          onRefresh: () =>
              ref.refresh(publicStationReadingsProvider(alias).future),
          child: ResponsiveListView(
            physics: const AlwaysScrollableScrollPhysics(),
            maxContentWidth: 760,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                child: Text(
                  'Station $alias',
                  style: const TextStyle(color: AppColors.textSecondary),
                ),
              ),
              if (rows.isEmpty)
                const _Section('No recent readings', [
                  Text(
                    'The newest part of the chain holds no reading from this station.',
                  ),
                ])
              else ...[
                _Section('Latest reading', [_Latest(rows.first)]),
                if (rows.length > 1)
                  _Section('Earlier readings', [
                    for (final row in rows.skip(1).take(earlierReadings))
                      _Earlier(row),
                  ]),
              ],
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 6,
                ),
                child: StationCalibrationCard(
                  stationId: alias,
                  hideWhenOff: true,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section(this.title, this.children);

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Card(
    margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text(title, style: Theme.of(context).textTheme.titleMedium),
          ),
          const SizedBox(height: 8),
          ...children,
        ],
      ),
    ),
  );
}

const _notMeasured = 'Not reported';

String _when(BuildContext context, AppPreferences p, PublicReading reading) {
  final at = reading.at;
  final time = at == null
      ? 'Time not reported'
      : AppFormatters.formatDateTime(context, p, at);
  return reading.synthetic ? '$time · test data' : time;
}

String? _temperature(BuildContext context, AppPreferences p, double? value) =>
    value == null
    ? null
    : AppFormatters.formatTemperature(context, p, value, fractionDigits: 1);

String? _pressure(BuildContext context, AppPreferences p, double? value) =>
    value == null ? null : AppFormatters.formatPressure(context, p, value);

class _Latest extends ConsumerWidget {
  const _Latest(this.reading);

  final PublicReading reading;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = ref.watch(appPreferencesProvider).preferences;
    final humidity = reading.humidityPct;
    final wind = reading.windSpeedMs;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          _when(context, p, reading),
          style: const TextStyle(color: AppColors.textSecondary),
        ),
        const SizedBox(height: 8),
        for (final (label, value) in [
          ('Temperature', _temperature(context, p, reading.temperatureC)),
          (
            'Humidity',
            humidity == null ? null : '${humidity.toStringAsFixed(0)}%',
          ),
          ('Pressure', _pressure(context, p, reading.pressureHpa)),
          (
            'Wind',
            wind == null
                ? null
                : AppFormatters.formatWindSpeed(context, p, wind * 3.6),
          ),
        ])
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Row(
              children: [
                Expanded(child: Text(label)),
                Text(
                  value ?? _notMeasured,
                  style: value == null
                      ? const TextStyle(color: AppColors.textSecondary)
                      : const TextStyle(fontWeight: FontWeight.bold),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _Earlier extends ConsumerWidget {
  const _Earlier(this.reading);

  final PublicReading reading;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = ref.watch(appPreferencesProvider).preferences;
    final humidity = reading.humidityPct;
    final values = [
      ?_temperature(context, p, reading.temperatureC),
      if (humidity != null) '${humidity.toStringAsFixed(0)}%',
      ?_pressure(context, p, reading.pressureHpa),
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _when(context, p, reading),
            style: const TextStyle(
              color: AppColors.textSecondary,
              fontSize: 12,
            ),
          ),
          Text(values.isEmpty ? _notMeasured : values.join(' · ')),
        ],
      ),
    );
  }
}
