import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../../../../services/crypto/station_signing.dart';
import '../../../../services/crypto/transfer_signing_domain.dart';
import 'station_owner_api.dart';
import 'station_owner_service.dart'
    show StationOwnerCancelled, StationSessionOpener;

// The phone station owner's yes or no to the permanent public archive (backend
// station-archive-consent-routes.ts). The wallet key signs one message on this
// phone. It binds the exact notice on screen: the hash and the message are made
// here from checked fields, so this never signs bytes the server handed over.

/// How long a signed answer may take to arrive. The backend refuses more than
/// 10 minutes.
const int archiveAnswerValiditySeconds = 300;

/// An answer that reached the server just before it expired may need a moment
/// to be stored.
const int archiveAnswerSettleSeconds = 60;

@immutable
class ArchiveNotice {
  const ArchiveNotice({required this.version, required this.paragraphs});
  final String version;
  final List<String> paragraphs;
}

/// What the backend says about this wallet's own phone station.
@immutable
class ArchiveConsentView {
  const ArchiveConsentView._({
    required this.answer,
    required this.answeredAt,
    required this.archiving,
    required this.canSayYes,
    required this.cannotJoinBecause,
    required this.stoppedByHand,
    required this.stationChanged,
    required this.firstArchivedDay,
    required this.notice,
    required this.stationId,
    required this.ownerAddress,
    required this.counter,
    required this.serverTime,
  });

  /// `yes`, `no`, or null when the owner has not answered.
  final String? answer;

  /// Unix seconds.
  final int? answeredAt;
  final bool archiving;
  final bool canSayYes;

  /// One plain sentence when the station itself cannot join.
  final String? cannotJoinBecause;
  final bool stoppedByHand;
  final bool stationChanged;

  /// YYYY-MM-DD, UTC. Null when no yes is in force.
  final String? firstArchivedDay;
  final ArchiveNotice notice;
  final String stationId;
  final String ownerAddress;
  final int counter;
  final int serverTime;

  /// Strict: anything not understood throws [FormatException], so the app never
  /// shows or signs a guess. The answer must be about [stationId], owned by
  /// [ownerAddress], on the network this app signs for.
  factory ArchiveConsentView.fromJson(
    Object? raw, {
    required String stationId,
    required String ownerAddress,
    required TransferSigningDomain domain,
  }) {
    Never bad() => throw const FormatException('archive answer not readable');
    bool positive(Object? v) => v is int && v > 0;
    if (raw is! Map || raw['success'] != true || raw['needsNewId'] != false) {
      bad();
    }
    final notice = raw['notice'];
    final sign = raw['sign'];
    if (notice is! Map || sign is! Map) bad();
    for (final key in const [
      'archiving',
      'canSayYes',
      'stoppedByHand',
      'stationChanged',
    ]) {
      if (raw[key] is! bool) bad();
    }
    final answer = raw['answer'];
    final answeredAt = raw['answeredAt'];
    if (answer == null
        ? answeredAt != null
        : (answer != 'yes' && answer != 'no') || !positive(answeredAt)) {
      bad();
    }
    final firstDay = raw['firstArchivedDay'];
    if (firstDay != null &&
        (firstDay is! String ||
            !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(firstDay) ||
            DateTime.tryParse('${firstDay}T00:00:00Z') == null)) {
      bad();
    }
    final reason = raw['cannotJoinBecause'];
    if (reason != null &&
        (reason is! String || reason.trim().isEmpty || reason.length > 300)) {
      bad();
    }
    final paragraphs = notice['paragraphs'];
    final version = notice['version'];
    if (paragraphs is! List ||
        paragraphs.isEmpty ||
        paragraphs.any((p) => p is! String || p.trim().isEmpty) ||
        version is! String ||
        version.isEmpty ||
        notice['kind'] != 'phone') {
      bad();
    }
    final shown = List<String>.unmodifiable(paragraphs.cast<String>());
    if (notice['sha256'] != archiveNoticeSha256(shown)) bad();
    if (sign['stationId'] != stationId ||
        sign['ownerAddress'] != ownerAddress ||
        sign['chainId'] != domain.chainId ||
        sign['networkId'] != domain.networkId ||
        !positive(sign['counter']) ||
        !positive(sign['serverTime'])) {
      bad();
    }
    return ArchiveConsentView._(
      answer: answer as String?,
      answeredAt: answeredAt as int?,
      archiving: raw['archiving'] as bool,
      canSayYes: raw['canSayYes'] as bool,
      cannotJoinBecause: reason as String?,
      stoppedByHand: raw['stoppedByHand'] as bool,
      stationChanged: raw['stationChanged'] as bool,
      firstArchivedDay: firstDay as String?,
      notice: ArchiveNotice(version: version, paragraphs: shown),
      stationId: stationId,
      ownerAddress: ownerAddress,
      counter: sign['counter'] as int,
      serverTime: sign['serverTime'] as int,
    );
  }

  /// Same notice, answer and number: what the owner read is still true.
  bool sameQuestionAs(ArchiveConsentView other) =>
      notice.version == other.notice.version &&
      listEquals(notice.paragraphs, other.notice.paragraphs) &&
      answer == other.answer &&
      counter == other.counter &&
      stationId == other.stationId &&
      ownerAddress == other.ownerAddress;
}

/// Certainly not stored: refused by the server, or stopped before sending. The
/// text is fixed in the app.
class ArchiveAnswerRefused implements Exception {
  const ArchiveAnswerRefused(this.message);
  final String message;

  static ArchiveAnswerRefused fromCode(Object? code) => ArchiveAnswerRefused(
    switch (code) {
      'NOT_THE_OWNER' => 'Only the wallet that owns this station can answer.',
      'NOTICE_CHANGED' => changed,
      'ANSWER_EXPIRED' => 'This answer took too long to arrive. Try again.',
      'STATION_NOT_ACTIVE' =>
        'This station is not active right now, so it cannot join the archive.',
      'POSITION_TOO_EXACT' =>
        "This station's public position on the chain is more exact than 0.1 "
            'degree, so it cannot join the archive.',
      'RATE_LIMITED' => 'Too many requests. Wait a moment and try again.',
      _ => 'Your answer was not accepted. Nothing was changed.',
    },
  );

  static const changed =
      'Something here has changed. Read the notice again before you answer.';

  @override
  String toString() => 'ArchiveAnswerRefused($message)';
}

/// An answer that was sent, and what is known about it.
@immutable
class SentArchiveAnswer {
  const SentArchiveAnswer({
    required this.yes,
    required this.counter,
    required this.expiresAt,
    required this.stored,
    this.readAgain = false,
  });
  final bool yes;
  final int counter;

  /// Unix seconds on the server's clock.
  final int expiresAt;

  /// The server confirmed it.
  final bool stored;

  /// The state was read again after sending, successfully or not.
  final bool readAgain;

  String get word => yes ? 'yes' : 'no';

  SentArchiveAnswer afterReading() => SentArchiveAnswer(
    yes: yes,
    counter: counter,
    expiresAt: expiresAt,
    stored: stored,
    readAgain: true,
  );

  /// The counter decides: it moves only when an answer is stored. While it has
  /// not moved, a lost answer can still arrive until its signature expires.
  ArchiveAnswerFate fate(ArchiveConsentView? now) {
    final view = readAgain ? now : null;
    if (view != null && view.counter > counter) {
      return view.answer == word
          ? ArchiveAnswerFate.inForce
          : ArchiveAnswerFate.overtaken;
    }
    if (stored) return ArchiveAnswerFate.stored;
    if (view == null) return ArchiveAnswerFate.unknown;
    return view.serverTime > expiresAt + archiveAnswerSettleSeconds
        ? ArchiveAnswerFate.lost
        : ArchiveAnswerFate.mayArrive;
  }
}

enum ArchiveAnswerFate { inForce, overtaken, stored, mayArrive, lost, unknown }

class StationArchiveService {
  StationArchiveService({
    required this._dio,
    required this._openSession,
    required this._hasSession,
    TransferSigningDomain Function()? domain,
  }) : _domain = domain ?? (() => TransferSigningDomain.configured);

  final Dio _dio;
  final StationSessionOpener _openSession;

  /// Whether the wallet is signed in to the backend. Without it the public edge
  /// answers 404, which would look like "not offered".
  final Future<bool> Function() _hasSession;
  final TransferSigningDomain Function() _domain;

  static String path(String stationId) =>
      '/station-archive-consent/${stationAliasOf(stationId)}';

  /// Null when the backend does not offer this. Throws when it cannot be read.
  Future<ArchiveConsentView?> read(String ownerAddress) async {
    if (!await _hasSession()) {
      throw const StationOwnerException(StationOwnerRefusal.loginRequired);
    }
    final owner = ownerAddress.trim().toLowerCase();
    final stationId = deriveMobileStationId(owner);
    final Response<dynamic> response;
    try {
      response = await _dio.get<dynamic>(path(stationId));
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) return null;
      rethrow;
    }
    return ArchiveConsentView.fromJson(
      response.data,
      stationId: stationId,
      ownerAddress: owner,
      domain: _domain(),
    );
  }

  /// Unlock the wallet key, read the question again, sign ONE answer and send it
  /// once. Throws only when the answer is certainly not stored. A result with
  /// `stored: false` means nobody knows yet; nothing here signs or sends again.
  Future<SentArchiveAnswer> answer(
    ArchiveConsentView shown, {
    required bool yes,
  }) async {
    final session = await _openSession();
    if (session == null) throw const StationOwnerCancelled();
    final Map<String, Object> body;
    final int expiresAt;
    try {
      // The wallet may have been switched since the notice was loaded.
      if (session.ownerAddress != shown.ownerAddress ||
          session.stationId != shown.stationId) {
        throw const ArchiveAnswerRefused(ArchiveAnswerRefused.changed);
      }
      // The expiry counts from the server's clock, so it must be a fresh one.
      final now = await read(session.ownerAddress);
      if (now == null ||
          !now.sameQuestionAs(shown) ||
          (yes && !now.canSayYes)) {
        throw const ArchiveAnswerRefused(ArchiveAnswerRefused.changed);
      }
      expiresAt = now.serverTime + archiveAnswerValiditySeconds;
      final signed = await session.signArchiveConsent(
        yes: yes,
        paragraphs: shown.notice.paragraphs,
        noticeVersion: shown.notice.version,
        counter: shown.counter,
        expiresAt: expiresAt,
      );
      body = {
        'answer': yes ? 'yes' : 'no',
        'noticeKind': 'phone',
        'noticeVersion': shown.notice.version,
        'noticeSha256': archiveNoticeSha256(shown.notice.paragraphs),
        'counter': shown.counter,
        'expiresAt': expiresAt,
        'ownerPubkey': signed.publicKeyHex,
        'signature': signed.signatureHex,
      };
    } finally {
      session.close();
    }
    return SentArchiveAnswer(
      yes: yes,
      counter: shown.counter,
      expiresAt: expiresAt,
      stored: await _send(shown.stationId, body),
    );
  }

  /// True when the server confirmed it, false when that is not known.
  Future<bool> _send(String stationId, Map<String, Object> body) async {
    try {
      final response = await _dio.post<dynamic>(
        path(stationId),
        data: body,
        options: Options(extra: const {'noRetry': true, 'noAuthRetry': true}),
      );
      final data = response.data;
      return data is Map &&
          data['success'] == true &&
          data['answer'] == body['answer'];
    } on DioException catch (e) {
      final status = e.response?.statusCode ?? 0;
      final data = e.response?.data;
      final error = data is Map ? data['error'] : null;
      final code = error is Map ? error['code'] : null;
      if (status >= 400 &&
          status < 500 &&
          status != 408 &&
          // Another answer took this number: which one counts must be read.
          code != 'ANSWER_OUT_OF_DATE') {
        throw ArchiveAnswerRefused.fromCode(code);
      }
      return false;
    }
  }
}
