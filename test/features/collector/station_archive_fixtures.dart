import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:wrfcoin_mobile/features/collector/data/services/station_archive_service.dart';
import 'package:wrfcoin_mobile/services/auth/biometric_service.dart';
import 'package:wrfcoin_mobile/services/crypto/key_manager.dart';
import 'package:wrfcoin_mobile/services/crypto/station_signing.dart';
import 'package:wrfcoin_mobile/services/crypto/transfer_signing_domain.dart';

import '../../test_helpers/fakes.dart';
import 'station_owner_fixtures.dart';

const archiveDomain = TransferSigningDomain(
  chainId: '888',
  networkId: 'testnet',
);

// Printed by the backend's own code (station-archive-consent.ts) for the
// synthetic seed 07…07, the notice below, a yes, counter 3 and this expiry. Its
// checkConsentRecord accepts this signature.
const archiveNotice = [
  "If you say yes, your station's daily readings go into a public archive that anyone can copy, and a copy can never be taken back.",
  "Each file shows a station code, not your name. People can still link that code to you. For a phone station, anyone who knows your wallet address can work out the code.",
  "The readings can also be matched to the public station history, which shows the area your station is in to within 0.1 degree (about 11 km, or 7 miles).",
  "Nothing is archived unless you tell us yes; you can say no, or stop later, but stopping only keeps out new days.",
];
const archiveNoticeHash =
    '6a315ba6aafccc2278c33faf67787e9e56c493e1723d8379ce830beeed51c98b';
const archiveOwner = '0x791026e25cc1ba461167ffb5c6dc095c284bd92c';
const archiveStation = 'mob-7fe8d26b9fe9c060ea559732d5a6033e';
const archiveServerTime = 1800000000;
const archiveMessageHex =
    '777266636f696e5f73746174696f6e5f617263686976655f636f6e73656e745f76310300000038383807000000746573746e6574240000006d6f622d37666538643236623966653963303630656135353937333264356136303333652a000000307837393130323665323563633162613436313136376666623563366463303935633238346264393263030000007965730500000070686f6e650100000031400000003661333135626136616166636363323237386333336661663637373837653965353663343933653137323364383337396365383330626565656435316339386203000000000000002cd3496b00000000';
const archiveSignature =
    '5baba45451ca2cd66faaa18b6a58b75318ee4a776166c2705b184a2ea9b0b6b62794a60b456555bb7aa2d6bc18ae35cbc9ac6659caf14b739520c46e9d448106';
const archivePubkey =
    'ea4a6c63e29c520abef5507b132ec5f9954776aebebe7b92421eea691446d22c';

Map<String, dynamic> archiveJson({
  String? answer,
  int? answeredAt,
  bool archiving = false,
  bool canSayYes = true,
  String? cannotJoinBecause,
  bool stoppedByHand = false,
  bool stationChanged = false,
  String? firstArchivedDay,
  List<String> paragraphs = archiveNotice,
  int counter = 3,
  int serverTime = archiveServerTime,
}) => {
  'success': true,
  'needsNewId': false,
  'answer': answer,
  'answeredAt': answeredAt ?? (answer == null ? null : 1799900000),
  'archiving': archiving,
  'canSayYes': canSayYes,
  'cannotJoinBecause': cannotJoinBecause,
  'stoppedByHand': stoppedByHand,
  'stationChanged': stationChanged,
  'firstArchivedDay': firstArchivedDay,
  'notice': {
    'kind': 'phone',
    'version': '1',
    'sha256': archiveNoticeSha256(paragraphs),
    'paragraphs': paragraphs,
  },
  'sign': {
    'chainId': '888',
    'networkId': 'testnet',
    'stationId': archiveStation,
    'ownerAddress': archiveOwner,
    'counter': counter,
    'maxValiditySeconds': 600,
    'serverTime': serverTime,
  },
};

Map<String, dynamic> runningYes({int counter = 4}) => archiveJson(
  answer: 'yes',
  archiving: true,
  firstArchivedDay: '2027-01-16',
  counter: counter,
);

ArchiveConsentView archiveView([Map<String, dynamic>? json]) =>
    ArchiveConsentView.fromJson(
      json ?? archiveJson(),
      stationId: archiveStation,
      ownerAddress: archiveOwner,
      domain: archiveDomain,
    );

/// Answers from memory; no network.
class ArchiveServer implements HttpClientAdapter {
  Object? page = archiveJson();
  int pageStatus = 200;
  int postStatus = 201;
  Object? postBody;

  /// The answer never came back.
  bool postLost = false;
  final List<RequestOptions> requests = [];
  final List<Map<String, dynamic>> posts = [];

  /// While set, a read waits for it.
  Completer<void>? hold;

  /// Runs when an answer arrives, for example to change [page].
  VoidCallback? onPost;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    if (options.method == 'GET') {
      await hold?.future;
      return _json(page, pageStatus);
    }
    final body = Map<String, dynamic>.from(options.data as Map);
    posts.add(body);
    onPost?.call();
    if (postLost) {
      throw DioException.connectionError(
        requestOptions: options,
        reason: 'lost',
      );
    }
    return _json(
      postBody ?? {'success': true, 'answer': body['answer']},
      postStatus,
    );
  }

  ResponseBody _json(Object? body, int status) => ResponseBody.fromString(
    jsonEncode(body),
    status,
    headers: {
      'content-type': ['application/json'],
    },
  );

  @override
  void close({bool force = false}) {}
}

/// A wallet holding a synthetic key.
Future<KeyManager> archiveWallet([String seed = ownerSeedA]) async {
  final km = KeyManager(
    biometric: BiometricService(client: FakeLocalAuthClient()),
    storage: InMemoryKeyValueStorage(),
  );
  final address = (await ownerWallet(seed)).address;
  await km.storeKeys(mnemonic: 'x y', privateKey: seed, address: address);
  return km;
}

/// The real signing code over [wallet].
Future<StationSigningSession?> openArchiveSession(KeyManager wallet) =>
    StationSigningService(
      keyManager: wallet,
      domain: archiveDomain,
      isForeground: () => true,
    ).openSession();

Future<StationSigningSession?> archiveSession([
  String seed = ownerSeedA,
]) async => openArchiveSession(await archiveWallet(seed));

StationArchiveService archiveService(
  ArchiveServer server, {
  Future<StationSigningSession?> Function()? openSession,
  bool signedIn = true,
}) => StationArchiveService(
  dio: Dio(BaseOptions(baseUrl: 'https://api.example.org/api'))
    ..httpClientAdapter = server,
  openSession: openSession ?? archiveSession,
  hasSession: () async => signedIn,
  domain: () => archiveDomain,
);
