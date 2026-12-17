import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wrfcoin_mobile/features/collector/data/repositories/collector_repository_impl.dart';
import 'package:wrfcoin_mobile/features/collector/data/services/collector_preferences.dart';
import 'package:wrfcoin_mobile/features/collector/presentation/providers/collector_provider.dart';
import 'package:wrfcoin_mobile/features/collector/presentation/screens/collector_validation_screen.dart';
import 'package:wrfcoin_mobile/services/storage/local_db.dart';

import '../../../test_helpers/fakes.dart';

class _Notifier extends CollectorNotifier {
  @override
  CollectorState build() => const CollectorState();
}

class _Store extends FakeCollectorLocalStore {
  bool failReadings = false;
  bool failRuns = false;
  Completer<List<SensorReading>>? pending;

  @override
  Future<List<SensorReading>> getRecentReadings({int limit = 10}) async {
    if (failReadings) throw StateError('private database error');
    if (pending != null) return pending!.future;
    return super.getRecentReadings(limit: limit);
  }

  @override
  Future<List<CollectionRun>> getCollectionRuns({
    int limit = 50,
    Set<String>? kinds,
  }) async {
    if (failRuns) throw StateError('private database error');
    return super.getCollectionRuns(limit: limit, kinds: kinds);
  }
}

class _Repo extends FakeCollectorRepository {
  final _Store store = _Store();
  @override
  _Store get db => store;
}

class _Prefs extends CollectorPreferences {
  bool fail = false;
  @override
  Future<List<CollectorValidationEvent>> loadValidationEvents() async {
    if (fail) throw StateError('private preferences error');
    return [];
  }
}

void main() {
  late _Repo repo;
  late _Prefs prefs;
  setUp(() {
    repo = _Repo();
    prefs = _Prefs();
  });

  Future<void> show(WidgetTester t) async {
    t.view.physicalSize = const Size(390, 1600);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          collectorProvider.overrideWith(_Notifier.new),
          collectorRepositoryProvider.overrideWithValue(repo),
          collectorPreferencesProvider.overrideWithValue(prefs),
        ],
        child: const MaterialApp(home: CollectorValidationScreen()),
      ),
    );
    await t.pump();
  }

  testWidgets('a successful empty query is the only empty state', (t) async {
    await show(t);
    expect(find.text('No readings saved.'), findsOneWidget);
    expect(find.text('No runs recorded.'), findsOneWidget);
    expect(find.text('Retry'), findsNothing);
  });

  testWidgets('a slow reading fetch does not hide runs or report empty', (
    t,
  ) async {
    final pending = repo.store.pending = Completer<List<SensorReading>>();
    await show(t);
    expect(find.text('No readings saved.'), findsNothing);
    expect(find.text('No runs recorded.'), findsOneWidget);
    pending.complete([]);
    await t.pumpAndSettle();
    expect(find.text('No readings saved.'), findsOneWidget);
  });

  testWidgets('a failed reading fetch keeps saved run evidence and retries', (
    t,
  ) async {
    repo.store.failReadings = true;
    repo.store.collectionRuns = [
      CollectionRun(
        id: 1,
        kind: 'service',
        outcome: 'reading_saved',
        acceptedCount: 0,
        startedAt: DateTime.utc(2026),
        finishedAt: DateTime.utc(2026),
      ),
    ];
    await show(t);
    expect(find.text('No readings saved.'), findsNothing);
    expect(find.textContaining('service: reading_saved'), findsOneWidget);
    expect(find.textContaining('private'), findsNothing);
    repo.store.failReadings = false;
    await t.tap(find.text('Retry'));
    await t.pumpAndSettle();
    expect(find.text('Retry'), findsNothing);
    expect(find.text('No readings saved.'), findsOneWidget);
  });

  testWidgets(
    'a failed runs query is distinguishable from successful readings',
    (t) async {
      repo.store.failRuns = true;
      await show(t);
      expect(find.text('No runs recorded.'), findsNothing);
      expect(find.text('No readings saved.'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
      expect(find.textContaining('private'), findsNothing);
    },
  );

  testWidgets('log read errors end loading and can be refreshed', (t) async {
    prefs.fail = true;
    await show(t);
    expect(find.text('Retry'), findsOneWidget);
    expect(find.textContaining('private'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    prefs.fail = false;
    await t.tap(find.byTooltip('Refresh validation log'));
    await t.pumpAndSettle();
    expect(find.text('Retry'), findsNothing);
    expect(find.textContaining('No validation events'), findsOneWidget);
  });
}
