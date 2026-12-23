import 'package:flutter_test/flutter_test.dart';
import 'package:wrfcoin_mobile/core/feature_flags/build_flags.dart';
import 'package:wrfcoin_mobile/features/collector/data/services/station_archive_service.dart';
import 'package:wrfcoin_mobile/features/collector/data/services/station_owner_api.dart';
import 'package:wrfcoin_mobile/features/collector/data/services/station_owner_service.dart';
import 'package:wrfcoin_mobile/services/crypto/station_signing.dart';

import '../../station_archive_fixtures.dart';
import '../../station_owner_fixtures.dart';

Matcher _refused([String? message]) => throwsA(
  message == null
      ? isA<ArchiveAnswerRefused>()
      : isA<ArchiveAnswerRefused>().having((e) => e.message, 'text', message),
);

void main() {
  test('the build flag is off unless it says on', () {
    expect(StationArchiveGate.enabled, isFalse);
    expect(StationArchiveGate.resolve(' ON '), isTrue);
    for (final other in ['', 'off', 'true', '1', 'yes']) {
      expect(StationArchiveGate.resolve(other), isFalse, reason: other);
    }
  });

  group('the signed message', () {
    test('is byte for byte what the backend builds', () async {
      expect(archiveNoticeSha256(archiveNotice), archiveNoticeHash);
      final session = (await archiveSession())!;
      expect(session.ownerAddress, archiveOwner);
      expect(session.stationId, archiveStation);
      final signed = await session.signArchiveConsent(
        yes: true,
        paragraphs: archiveNotice,
        noticeVersion: '1',
        counter: 3,
        expiresAt: archiveServerTime + archiveAnswerValiditySeconds,
      );
      expect(
        signed.message.map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
        archiveMessageHex,
      );
      expect(signed.signatureHex, archiveSignature);
      expect(signed.publicKeyHex, archivePubkey);
    });
  });

  group('the backend answer', () {
    test('is read', () {
      final v = archiveView(archiveJson(cannotJoinBecause: 'Too exact.'));
      expect(v.answer, isNull);
      expect(v.notice.paragraphs, archiveNotice);
      expect(v.cannotJoinBecause, 'Too exact.');
      expect(archiveView(runningYes()).firstArchivedDay, '2027-01-16');
    });

    Map<String, dynamic> changed(String part, String key, Object? value) {
      final json = archiveJson();
      if (part.isEmpty) return json..[key] = value;
      return json..[part] = {...json[part] as Map, key: value};
    }

    final bad = <String, Map<String, dynamic>>{
      'no success': changed('', 'success', false),
      'a new id needed': changed('', 'needsNewId', true),
      'an unknown answer': changed('', 'answer', 'maybe'),
      'an answer without a date': changed('', 'answer', 'yes'),
      'a flag that is text': changed('', 'canSayYes', 'true'),
      'a bad day': changed('', 'firstArchivedDay', 'soon'),
      'a very long reason': changed('', 'cannotJoinBecause', 'x' * 301),
      'another text than its hash': changed('notice', 'paragraphs', ['Other.']),
      'no text': changed('notice', 'paragraphs', <String>[]),
      'the website notice': changed('notice', 'kind', 'website'),
      'another station': changed('sign', 'stationId', 'mob-${'0' * 32}'),
      'another owner': changed('sign', 'ownerAddress', '0x${'1a' * 20}'),
      'another chain': changed('sign', 'chainId', '111'),
      'another network': changed('sign', 'networkId', 'mainnet'),
      'no number': changed('sign', 'counter', 0),
      'no time': changed('sign', 'serverTime', null),
    };
    for (final MapEntry(key: name, value: json) in bad.entries) {
      test('is refused with $name', () {
        expect(() => archiveView(json), throwsFormatException);
      });
    }

    test('is asked for by alias, and a 404 means not offered', () async {
      final server = ArchiveServer();
      expect(await archiveService(server).read(archiveOwner), isNotNull);
      expect(
        server.requests.single.path,
        '/station-archive-consent/${stationAliasOf(archiveStation)}',
      );
      server.pageStatus = 404;
      expect(await archiveService(server).read(archiveOwner), isNull);
    });

    test('is not asked for without a sign-in', () async {
      final server = ArchiveServer();
      await expectLater(
        archiveService(server, signedIn: false).read(archiveOwner),
        throwsA(
          isA<StationOwnerException>().having(
            (e) => e.refusal,
            'refusal',
            StationOwnerRefusal.loginRequired,
          ),
        ),
      );
      expect(server.requests, isEmpty);
    });
  });

  group('answering', () {
    test('sends one signed yes that the backend accepts', () async {
      final server = ArchiveServer();
      final sent = await archiveService(server)
          .answer(archiveView(), yes: true);
      expect(sent.stored, isTrue);
      expect(server.posts.single, {
        'answer': 'yes',
        'noticeKind': 'phone',
        'noticeVersion': '1',
        'noticeSha256': archiveNoticeHash,
        'counter': 3,
        'expiresAt': archiveServerTime + 300,
        'ownerPubkey': archivePubkey,
        'signature': archiveSignature,
      });
      final post = server.requests.last;
      expect(post.extra['noRetry'], isTrue);
      expect(post.extra['noAuthRetry'], isTrue);
    });

    test('a no is signed as a no, also when a yes is not possible', () async {
      final server = ArchiveServer()..page = archiveJson(canSayYes: false);
      await archiveService(server)
          .answer(archiveView(archiveJson(canSayYes: false)), yes: false);
      final post = server.posts.single;
      expect(post['answer'], 'no');
      final message = stationArchiveConsentMessage(
        chainId: '888',
        networkId: 'testnet',
        stationId: archiveStation,
        ownerAddress: archiveOwner,
        answer: 'no',
        noticeKind: 'phone',
        noticeVersion: '1',
        noticeSha256: archiveNoticeHash,
        counter: 3,
        expiresAt: archiveServerTime + 300,
      );
      expect(
        await verifyEd25519(
          archivePubkey,
          post['signature'] as String,
          message,
        ),
        isTrue,
      );
    });

    test('the expiry counts from a fresh server time', () async {
      final server = ArchiveServer()
        ..page = archiveJson(serverTime: archiveServerTime + 5000);
      final sent = await archiveService(server)
          .answer(archiveView(), yes: true);
      expect(sent.expiresAt, archiveServerTime + 5300);
    });

    test('nothing is sent when the question changed meanwhile', () async {
      for (final page in [
        archiveJson(paragraphs: ['Another text.']),
        archiveJson(counter: 4),
        archiveJson(answer: 'no'),
        archiveJson(canSayYes: false),
      ]) {
        final server = ArchiveServer()..page = page;
        await expectLater(
          archiveService(server).answer(archiveView(), yes: true),
          _refused(ArchiveAnswerRefused.changed),
        );
        expect(server.posts, isEmpty);
      }
    });

    test('nothing is sent after a switch to another wallet', () async {
      final server = ArchiveServer();
      await expectLater(
        archiveService(
          server,
          openSession: () => archiveSession(ownerSeedB),
        ).answer(archiveView(), yes: true),
        _refused(ArchiveAnswerRefused.changed),
      );
      expect(server.requests, isEmpty);
    });

    test('nothing is sent when the owner does not unlock the key', () async {
      final server = ArchiveServer();
      await expectLater(
        archiveService(
          server,
          openSession: () async => null,
        ).answer(archiveView(), yes: true),
        throwsA(isA<StationOwnerCancelled>()),
      );
      expect(server.requests, isEmpty);
    });

    test('the key is dropped afterwards, also after a failure', () async {
      for (final page in [archiveJson(), archiveJson(counter: 9)]) {
        final session = (await archiveSession())!;
        try {
          await archiveService(
            ArchiveServer()..page = page,
            openSession: () async => session,
          ).answer(archiveView(), yes: true);
        } on ArchiveAnswerRefused {
          // Expected for the second page.
        }
        expect(() => session.publicKeyHex, throwsStateError);
      }
    });

    Object refusal(String code) => {
      'success': false,
      'error': {'code': code, 'message': 'server text'},
    };

    test('a refusal is certain, in the words of the app', () async {
      final server = ArchiveServer()
        ..postStatus = 409
        ..postBody = refusal('POSITION_TOO_EXACT');
      await expectLater(
        archiveService(server).answer(archiveView(), yes: true),
        _refused(
          "This station's public position on the chain is more exact than 0.1 "
          'degree, so it cannot join the archive.',
        ),
      );
      server.postBody = refusal('SOMETHING_NEW');
      await expectLater(
        archiveService(server).answer(archiveView(), yes: true),
        _refused('Your answer was not accepted. Nothing was changed.'),
      );
    });

    test('anything else is not known, and is sent only once', () async {
      final cases = <String, void Function(ArchiveServer)>{
        'no reply': (s) => s.postLost = true,
        'a gateway failure': (s) => s.postStatus = 502,
        'a timeout': (s) => s.postStatus = 408,
        'an unclear reply': (s) => s.postBody = {'ok': 1},
        'the other answer': (s) =>
            s.postBody = {'success': true, 'answer': 'no'},
        'another answer first': (s) => s
          ..postStatus = 409
          ..postBody = refusal('ANSWER_OUT_OF_DATE'),
      };
      for (final MapEntry(key: name, value: prepare) in cases.entries) {
        final server = ArchiveServer();
        prepare(server);
        final sent = await archiveService(server)
            .answer(archiveView(), yes: true);
        expect(sent.stored, isFalse, reason: name);
        expect(server.posts, hasLength(1), reason: name);
      }
    });
  });

  test('what became of an answer is decided by the counter', () {
    const sent = SentArchiveAnswer(
      yes: true,
      counter: 3,
      expiresAt: archiveServerTime + 300,
      stored: false,
    );
    const confirmed = SentArchiveAnswer(
      yes: true,
      counter: 3,
      expiresAt: archiveServerTime + 300,
      stored: true,
    );
    ArchiveConsentView at(int time) =>
        archiveView(archiveJson(serverTime: time));
    final read = sent.afterReading();
    expect(sent.fate(archiveView()), ArchiveAnswerFate.unknown);
    expect(read.fate(null), ArchiveAnswerFate.unknown);
    expect(read.fate(archiveView(runningYes())), ArchiveAnswerFate.inForce);
    expect(
      read.fate(archiveView(archiveJson(answer: 'no', counter: 4))),
      ArchiveAnswerFate.overtaken,
    );
    expect(read.fate(at(archiveServerTime + 360)), ArchiveAnswerFate.mayArrive);
    expect(read.fate(at(archiveServerTime + 361)), ArchiveAnswerFate.lost);
    expect(confirmed.fate(null), ArchiveAnswerFate.stored);
    expect(confirmed.afterReading().fate(null), ArchiveAnswerFate.stored);
  });
}
