import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wrfcoin_mobile/core/feature_flags/build_flags.dart';
import 'package:wrfcoin_mobile/features/collector/data/models/station_owner_models.dart';
import 'package:wrfcoin_mobile/features/collector/presentation/providers/station_archive_providers.dart';
import 'package:wrfcoin_mobile/features/collector/presentation/providers/station_owner_providers.dart';
import 'package:wrfcoin_mobile/features/collector/presentation/screens/station_security_screen.dart';
import 'package:wrfcoin_mobile/features/collector/presentation/widgets/station_archive_card.dart';
import 'package:wrfcoin_mobile/features/wallet/data/models/wallet_model.dart';
import 'package:wrfcoin_mobile/features/wallet/presentation/providers/wallet_provider.dart';
import 'package:wrfcoin_mobile/services/crypto/key_manager.dart';

import '../station_archive_fixtures.dart';
import '../station_owner_fixtures.dart';

late final KeyManager _keys;

class _Wallet extends WalletNotifier {
  _Wallet(this.address);
  final String? address;

  @override
  Future<WalletModel?> build() async =>
      address == null ? null : WalletModel(address: address!, balance: null);
}

const _yes = 'Yes, archive my readings';
const _no = "No, don't archive them";
const _stop = 'Stop archiving new days';
const _none = 'Your answer: none yet. Nothing is archived.';
final _card = find.byKey(const Key('station-archive-card'));
final _notice = find.byKey(const Key('station-archive-notice'));

Future<void> _pump(
  WidgetTester t,
  ArchiveServer server, {
  bool? flag = true,
  bool signedIn = true,
  String? wallet = archiveOwner,
  Widget home = const Scaffold(
    body: SingleChildScrollView(child: StationArchiveCard()),
  ),
}) async {
  t.view.physicalSize = const Size(390, 2400);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    ProviderScope(
      retry: (_, _) => null,
      overrides: [
        if (flag != null) stationArchiveEnabledProvider.overrideWithValue(flag),
        walletProvider.overrideWith(() => _Wallet(wallet)),
        stationArchiveServiceProvider.overrideWithValue(
          archiveService(
            server,
            signedIn: signedIn,
            openSession: () => openArchiveSession(_keys),
          ),
        ),
        ownerStationLedgerProvider.overrideWith(
          (ref) async => OwnerLedger.fromJson(ledgerJson()),
        ),
        thisPhoneCollectPubkeyProvider.overrideWith((ref) async => null),
      ],
      child: MaterialApp(home: home),
    ),
  );
  await _settle(t);
}

/// Dio needs the test clock to move, and real signing needs real time.
Future<void> _settle(WidgetTester t, {bool Function()? until}) async {
  bool busy() =>
      find.text('Signing…').evaluate().isNotEmpty ||
      find.text('Checking…').evaluate().isNotEmpty;
  final done = until ?? () => !busy();
  for (var i = 0; i < 12 || (!done() && i < 1000); i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await t.pump(const Duration(milliseconds: 10));
  }
}

Future<void> _tap(WidgetTester t, String text) async {
  await t.tap(find.text(text));
  await _settle(t);
}

void main() {
  // Storing a key goes through a queue shared by the whole app. Used inside one
  // widget test, it would hang the next one.
  setUpAll(() async => _keys = await archiveWallet());

  testWidgets('with the default build nothing is shown and nothing is asked', (
    t,
  ) async {
    final server = ArchiveServer();
    await _pump(t, server, flag: null);
    expect(_card, findsNothing);
    expect(server.requests, isEmpty);
  });

  testWidgets('nothing is shown without a wallet or where it is not offered', (
    t,
  ) async {
    final server = ArchiveServer();
    await _pump(t, server, wallet: null);
    expect(_card, findsNothing);
    expect(server.requests, isEmpty);
    await t.pumpWidget(const SizedBox());
    server.pageStatus = 404;
    await _pump(t, server);
    expect(server.requests, hasLength(1));
    expect(_card, findsNothing);
  });

  testWidgets('it is part of the station security screen', (t) async {
    await _pump(t, ArchiveServer(), home: const StationSecurityScreen());
    expect(_card, findsOneWidget);
    expect(find.text('Your station is active.'), findsOneWidget);
  });

  testWidgets('shows the whole notice and two answers, and sends nothing on '
      'the first tap', (t) async {
    final server = ArchiveServer();
    await _pump(t, server);
    for (final paragraph in archiveNotice) {
      expect(
        find.descendant(of: _notice, matching: find.text(paragraph)),
        findsOneWidget,
      );
    }
    expect(find.text(_none), findsOneWidget);
    expect(find.text(_no), findsOneWidget);
    await _tap(t, _yes);
    expect(_notice, findsOneWidget);
    expect(find.text('You chose: yes, archive my readings.'), findsOneWidget);
    expect(server.posts, isEmpty);
    await _tap(t, 'Back');
    expect(find.text(_yes), findsOneWidget);
    expect(server.posts, isEmpty);
  });

  testWidgets('a yes is signed, sent once and shown from the next read', (
    t,
  ) async {
    final server = ArchiveServer();
    server.onPost = () => server.page = runningYes();
    await _pump(t, server);
    await _tap(t, _yes);
    invokeTwice(t, find.widgetWithText(OutlinedButton, 'Sign my yes'));
    await _settle(t);
    expect(server.posts.single['signature'], archiveSignature);
    expect(
      find.textContaining('Archiving starts with 16 Jan 2027 (UTC).'),
      findsOneWidget,
    );
    expect(find.text(_yes), findsNothing);
    expect(find.text(_stop), findsOneWidget);
  });

  testWidgets('stopping says what it cannot undo, with the notice in view', (
    t,
  ) async {
    final server = ArchiveServer()..page = runningYes(counter: 3);
    server.onPost = () => server.page = archiveJson(answer: 'no', counter: 4);
    await _pump(t, server);
    await _tap(t, _stop);
    expect(
      find.text(
        'Days already in the archive stay there. Nobody can take them back.',
      ),
      findsOneWidget,
    );
    expect(_notice, findsOneWidget);
    await _tap(t, 'Sign and stop');
    expect(server.posts.single['answer'], 'no');
    expect(find.textContaining('No new days are archived.'), findsOneWidget);
  });

  testWidgets('until the next read, the old state is not shown as true', (
    t,
  ) async {
    final server = ArchiveServer();
    server.onPost = () {
      server
        ..page = runningYes()
        ..hold = Completer<void>();
    };
    await _pump(t, server);
    await _tap(t, _yes);
    await t.tap(find.text('Sign my yes'));
    await _settle(
      t,
      until: () =>
          server.requests.last.method == 'GET' && server.posts.isNotEmpty,
    );
    expect(find.text('We have stored your "yes".'), findsOneWidget);
    expect(find.text(_none), findsNothing);
    expect(_notice, findsNothing);
    server.hold!.complete();
    await _settle(t);
    expect(find.textContaining('Archiving starts with'), findsOneWidget);
  });

  testWidgets('a lost answer is never shown as given or as not given', (
    t,
  ) async {
    final server = ArchiveServer()..postLost = true;
    server.onPost = () => server.pageStatus = 503;
    await _pump(t, server);
    await _tap(t, _yes);
    await _tap(t, 'Sign my yes');
    expect(
      find.text(
        'Your answer: unknown. We could not find out whether your "yes" '
        'arrived.',
      ),
      findsOneWidget,
    );
    expect(find.text(_none), findsNothing);
    expect(find.text(_yes), findsNothing);
    server
      ..pageStatus = 200
      ..page = runningYes();
    await _tap(t, 'Check again');
    expect(find.textContaining('Archiving starts with'), findsOneWidget);
    expect(server.posts, hasLength(1));
  });

  testWidgets('an answer that may still arrive is said to', (t) async {
    final server = ArchiveServer()..postLost = true;
    await _pump(t, server);
    await _tap(t, _yes);
    await _tap(t, 'Sign my yes');
    expect(find.textContaining('It can still arrive until'), findsOneWidget);
    expect(find.text('Check again'), findsOneWidget);
  });

  testWidgets('a stored answer stays stored when the page cannot be read', (
    t,
  ) async {
    final server = ArchiveServer();
    server.onPost = () => server.pageStatus = 503;
    await _pump(t, server);
    await _tap(t, _no);
    await _tap(t, 'Sign my no');
    expect(find.textContaining('We have stored your "no".'), findsOneWidget);
    expect(find.text(_none), findsNothing);
  });

  testWidgets('a changed notice is shown before it can be answered', (t) async {
    final server = ArchiveServer();
    await _pump(t, server);
    await _tap(t, _yes);
    server.page = archiveJson(paragraphs: ['A new text.']);
    await _tap(t, 'Sign my yes');
    expect(server.posts, isEmpty);
    expect(find.text('A new text.'), findsOneWidget);
    expect(
      find.text(
        'Something here has changed. Read the notice again before you answer.',
      ),
      findsOneWidget,
    );
    expect(find.text(_yes), findsOneWidget);
  });

  testWidgets('a station that cannot join gets the reason and no yes', (
    t,
  ) async {
    final server = ArchiveServer()
      ..page = archiveJson(canSayYes: false, cannotJoinBecause: 'A reason.');
    await _pump(t, server);
    expect(find.text(_yes), findsNothing);
    expect(find.text(_no), findsOneWidget);
    expect(find.text('A reason.'), findsOneWidget);
  });

  testWidgets('without a sign-in, or when it cannot be read, it says so', (
    t,
  ) async {
    await _pump(t, ArchiveServer(), signedIn: false);
    expect(
      find.text('Sign in with this wallet to see the archive question.'),
      findsOneWidget,
    );
    await t.pumpWidget(const SizedBox());
    await _pump(t, ArchiveServer()..pageStatus = 503);
    expect(
      find.textContaining('Your archive answer cannot be shown right now.'),
      findsOneWidget,
    );
    expect(find.textContaining('Your answer:'), findsNothing);
  });

  test('a yes that ended says why', () {
    String line(Map<String, dynamic> json) =>
        archiveStatusLine(archiveView(json));
    expect(
      line(archiveJson(answer: 'yes', stoppedByHand: true)),
      contains('We have stopped archiving this station'),
    );
    expect(
      line(archiveJson(answer: 'yes', stationChanged: true)),
      contains('so this yes has ended'),
    );
    expect(
      line(archiveJson(answer: 'yes')),
      contains('The notice has changed since then.'),
    );
    expect(
      line(
        archiveJson(
          answer: 'yes',
          firstArchivedDay: '2027-01-16',
          cannotJoinBecause: 'A reason.',
        ),
      ),
      contains('No new days are archived. A reason.'),
    );
  });
}
