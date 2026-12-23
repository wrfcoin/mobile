import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../calibration/presentation/station_calibration_card.dart';
import '../providers/station_profile_provider.dart';
import '../widgets/quality_badge.dart';
import '../widgets/share_card.dart';

/// Full-screen station profile page: what the server knows about the station,
/// its calibration, and a shareable card.
class StationProfileScreen extends ConsumerWidget {
  final String stationId;

  const StationProfileScreen({super.key, required this.stationId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profileAsync = ref.watch(stationProfileProvider(stationId));

    return Scaffold(
      appBar: AppBar(title: const Text('Station Profile')),
      body: profileAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, stack) => Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              error is StationProfileNotFound
                  ? const Icon(
                      Icons.search_off,
                      size: 48,
                      color: AppColors.textSecondary,
                    )
                  : const Icon(
                      Icons.error_outline,
                      size: 48,
                      color: AppColors.error,
                    ),
              const SizedBox(height: 16),
              Text(
                error is StationProfileNotFound
                    ? 'No profile for this station yet'
                    : 'Failed to load station profile',
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurface,
                ),
              ),
              const SizedBox(height: 8),
              TextButton(
                onPressed: () =>
                    ref.invalidate(stationProfileProvider(stationId)),
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
        data: (profile) => _ProfileBody(profile: profile),
      ),
    );
  }
}

class _ProfileBody extends StatefulWidget {
  final StationProfile profile;

  const _ProfileBody({required this.profile});

  @override
  State<_ProfileBody> createState() => _ProfileBodyState();
}

class _ProfileBodyState extends State<_ProfileBody> {
  final GlobalKey _shareCardKey = GlobalKey();

  StationProfile get profile => widget.profile;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        // Hero section
        _buildHeroSection(context),
        const SizedBox(height: 20),

        // Readings: how many, or why there are none to show
        _buildReadings(context),
        const SizedBox(height: 20),

        // Signed sensor calibration
        StationCalibrationCard(stationId: profile.id, hideWhenOff: true),
        const SizedBox(height: 20),

        // Share section (hidden card + button)
        _buildShareSection(context),
        const SizedBox(height: 32),
      ],
    );
  }

  Widget _buildHeroSection(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        profile.name,
                        style: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      CalibrationBadge(stationId: profile.id),
                    ],
                  ),
                ),
                if (profile.quality case final quality?)
                  QualityBadge(quality: quality),
              ],
            ),
            const Divider(height: 32),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: [
                if (profile.memberSince case final since?)
                  _HeroStat(
                    icon: Icons.calendar_today,
                    label: 'Member since',
                    value: DateFormat('MMM yyyy').format(since),
                  ),
                _HeroStat(
                  icon: Icons.bar_chart,
                  label: 'Total readings',
                  value: profile.readingsText,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildReadings(BuildContext context) {
    final (icon, title, subtitle) = switch (profile.totalReadings) {
      null => (
        Icons.cloud_off,
        'Readings unavailable',
        'The server did not say how many readings this station has sent. There may be some we cannot show.',
      ),
      0 => (
        Icons.hourglass_empty,
        'No readings yet',
        'They are counted here after the station sends its first one.',
      ),
      _ => (
        Icons.cloud_done,
        '${profile.readingsText} readings sent',
        'Your data helps improve weather predictions for everyone',
      ),
    };
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Readings',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 16),
            _InfoTile(icon: icon, title: title, subtitle: subtitle),
            if (profile.rank case final rank?) ...[
              const SizedBox(height: 12),
              _InfoTile(
                icon: Icons.emoji_events,
                title: 'Rank #$rank',
                subtitle: 'By number of readings, among all contributors',
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildShareSection(BuildContext context) {
    return Column(
      children: [
        // The share card is rendered offscreen for capture
        Offstage(
          child: ShareCard(profile: profile, repaintKey: _shareCardKey),
        ),
        SizedBox(
          width: double.infinity,
          child: ElevatedButton.icon(
            icon: const Icon(Icons.share),
            label: const Text('Share Station Card'),
            onPressed: () => ShareCardHelper.shareStationCard(_shareCardKey),
          ),
        ),
      ],
    );
  }
}

// -- Helper widgets --

class _HeroStat extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;

  const _HeroStat({
    required this.icon,
    required this.label,
    required this.value,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Icon(icon, size: 16, color: AppColors.textSecondary),
        const SizedBox(height: 4),
        Text(
          value,
          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
        ),
        Text(
          label,
          style: const TextStyle(color: AppColors.textSecondary, fontSize: 11),
        ),
      ],
    );
  }
}

class _InfoTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;

  const _InfoTile({
    required this.icon,
    required this.title,
    required this.subtitle,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.surfaceLight.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Icon(icon, size: 24, color: AppColors.textSecondary),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: const TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
