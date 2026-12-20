import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../services/storage/local_db.dart';
import '../../data/repositories/collector_repository_impl.dart';
import '../../data/services/collector_preferences.dart';
import '../providers/collector_provider.dart';
import '../widgets/pressure_receipt_card.dart';

class CollectorValidationScreen extends ConsumerStatefulWidget {
  const CollectorValidationScreen({super.key});

  @override
  ConsumerState<CollectorValidationScreen> createState() =>
      _CollectorValidationScreenState();
}

class _CollectorValidationScreenState
    extends ConsumerState<CollectorValidationScreen> {
  late Future<List<SensorReading>> _readings;
  late Future<List<CollectionRun>> _runs;
  late Future<List<CollectorValidationEvent>> _events;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    // Read independently so a broken table never hides the other history.
    _readings = Future.sync(
      () =>
          ref.read(collectorRepositoryProvider).db.getRecentReadings(limit: 20),
    );
    _runs = Future.sync(
      () =>
          ref.read(collectorRepositoryProvider).db.getCollectionRuns(limit: 40),
    );
    _events = Future.sync(
      () => ref.read(collectorPreferencesProvider).loadValidationEvents(),
    );
    try {
      await Future.wait<Object>([_readings, _runs, _events]);
    } catch (_) {
      // Each FutureBuilder displays its own error. Never expose raw database errors.
    }
  }

  Future<void> _refresh() {
    if (!mounted) return Future.value();
    final loading = _load();
    setState(() {});
    return loading;
  }

  Widget _section<T>(
    Future<List<T>> future,
    String label,
    Widget Function(List<T>) content,
  ) {
    return FutureBuilder<List<T>>(
      future: future,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return Padding(
            padding: const EdgeInsets.all(16),
            child: LinearProgressIndicator(semanticsLabel: 'Loading $label'),
          );
        }
        if (snapshot.hasError) {
          return Card(
            child: ListTile(
              title: Text('Could not load $label.'),
              trailing: TextButton(
                onPressed: _refresh,
                child: const Text('Retry'),
              ),
            ),
          );
        }
        return content(snapshot.requireData);
      },
    );
  }

  Future<void> _runCollectNow() async {
    await ref.read(collectorProvider.notifier).collectNow();
    await _refresh();
  }

  Future<void> _runSyncNow() async {
    await ref.read(collectorProvider.notifier).syncPendingData();
    await _refresh();
  }

  Future<void> _clearLog() async {
    await ref.read(collectorProvider.notifier).clearValidationEvents();
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(collectorProvider);
    ref.listen<CollectorState>(collectorProvider, (previous, next) {
      if (previous == null) return;
      if (previous.lastSyncAttemptAt != next.lastSyncAttemptAt ||
          previous.syncedSubmissionCount != next.syncedSubmissionCount ||
          previous.pendingSyncCount != next.pendingSyncCount) {
        _refresh();
      }
    });

    return Scaffold(
      appBar: AppBar(
        title: const Text('Collector Validation'),
        actions: [
          IconButton(
            tooltip: 'Refresh validation log',
            icon: const Icon(Icons.refresh),
            onPressed: _refresh,
          ),
          IconButton(
            tooltip: 'Clear validation log',
            icon: const Icon(Icons.delete_outline),
            onPressed: _clearLog,
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (state.lastWorkReceipt case final receipt?)
              PressureReceiptCard(receipt:receipt,commitId:state.lastCommitId),
            _section(
              _readings,
              'recent readings',
              (readings) => _HistoryCard(
                title: 'Recent readings',
                empty: 'No readings saved.',
                rows: [
                  for (final reading in readings)
                    (
                      _formatDateTime(reading.timestamp),
                      [
                        _readingSourceLabel(reading.source),
                        if (reading.locationSource != null)
                          '${reading.locationSource} location',
                        reading.synced ? 'Uploaded' : 'Queued',
                      ].join(' · '),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            _section(
              _runs,
              'recent runs',
              (runs) => _HistoryCard(
                title: 'Recent runs',
                empty: 'No runs recorded.',
                rows: [
                  for (final run in runs)
                    (
                      _formatDateTime(run.startedAt),
                      '${run.kind}: ${run.outcome}'
                          '${run.acceptedCount > 0 ? ' (${run.acceptedCount})' : ''}'
                          '${run.detail == null ? '' : ' (${run.detail})'}',
                    ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Live Loop Snapshot',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 12),
                    _SummaryRow(
                      label: 'Pending queue',
                      value: '${state.pendingSyncCount}',
                    ),
                    const SizedBox(height: 8),
                    _SummaryRow(
                      label: 'Synced submissions',
                      value: '${state.syncedSubmissionCount}',
                    ),
                    const SizedBox(height: 8),
                    _SummaryRow(
                      label: 'Last submission',
                      value: state.lastSubmissionId ?? 'None yet',
                    ),
                    const SizedBox(height: 8),
                    _SummaryRow(
                      label: 'Backend status',
                      value: state.lastSubmissionStatus ?? 'Unknown',
                    ),
                    const SizedBox(height: 8),
                    _SummaryRow(
                      label: 'Last sync attempt',
                      value: state.lastSyncAttemptAt == null
                          ? 'Never'
                          : _formatDateTime(state.lastSyncAttemptAt!),
                    ),
                    if (state.syncMessage != null) ...[
                      const SizedBox(height: 8),
                      _SummaryRow(
                        label: 'Last sync message',
                        value: state.syncMessage!,
                      ),
                    ],
                    const SizedBox(height: 16),
                    Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      children: [
                        FilledButton.icon(
                          onPressed: state.isCollectingNow || state.isSyncing
                              ? null
                              : _runCollectNow,
                          icon: state.isCollectingNow
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.sensors),
                          label: const Text('Collect now'),
                        ),
                        OutlinedButton.icon(
                          onPressed: state.isSyncing ? null : _runSyncNow,
                          icon: state.isSyncing
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.cloud_upload_outlined),
                          label: const Text('Sync pending'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            const Text(
              'Validation Log',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 12),
            _section(_events, 'the validation log', (events) {
              if (events.isEmpty) {
                return const Card(
                  child: Padding(
                    padding: EdgeInsets.all(16),
                    child: Text(
                      'No validation events recorded yet. Run a collect or sync cycle on-device to populate this log.',
                      style: TextStyle(color: AppColors.textSecondary),
                    ),
                  ),
                );
              }

              return Column(
                children: events
                    .map(
                      (event) => Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: Card(
                          child: ListTile(
                            title: Text(event.code),
                            subtitle: Text(event.message),
                            trailing: Text(
                              _formatDateTime(event.timestamp),
                              style: const TextStyle(
                                color: AppColors.textSecondary,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        ),
                      ),
                    )
                    .toList(growable: false),
              );
            }),
          ],
        ),
      ),
    );
  }

  String _readingSourceLabel(String? source) => switch (source) {
    'service' => 'Foreground service',
    'app' => 'In app',
    'manual' => 'Manual',
    null => 'Legacy reading',
    final other => other,
  };

  String _formatDateTime(DateTime dt) {
    final month = dt.month.toString().padLeft(2, '0');
    final day = dt.day.toString().padLeft(2, '0');
    final hour = dt.hour.toString().padLeft(2, '0');
    final minute = dt.minute.toString().padLeft(2, '0');
    return '$month/$day $hour:$minute';
  }
}

class _SummaryRow extends StatelessWidget {
  final String label;
  final String value;

  const _SummaryRow({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 132,
          child: Text(
            label,
            style: const TextStyle(color: AppColors.textSecondary),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            value,
            style: const TextStyle(fontWeight: FontWeight.w500),
          ),
        ),
      ],
    );
  }
}

/// A short log, readable on any build of the app.
class _HistoryCard extends StatelessWidget {
  const _HistoryCard({
    required this.title,
    required this.empty,
    required this.rows,
  });

  final String title;
  final String empty;
  final List<(String, String)> rows;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            if (rows.isEmpty)
              Text(
                empty,
                style: const TextStyle(color: AppColors.textSecondary),
              ),
            for (final (time, what) in rows)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      time,
                      style: const TextStyle(
                        color: AppColors.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                    Text(what),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
