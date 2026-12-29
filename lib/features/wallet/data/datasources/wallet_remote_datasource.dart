import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/constants/api_constants.dart';
import '../../../../core/errors/dio_error_mapper.dart';
import '../../../../core/network/app_network.dart';
import '../../../collector/data/models/station_owner_models.dart'
    show addressRawHex;
import '../../../../services/api/api_client.dart';
import '../../../../services/crypto/pq_hybrid.dart';
import '../../../../services/crypto/signed_transfer.dart';
import '../../../../services/crypto/wallet_setup_service.dart';
import '../../domain/pq_upgrade_notice.dart';
import '../models/tagged_key_status.dart';
import '../models/transfer_fee.dart';
import '../models/transaction_model.dart';
import '../models/transaction_page.dart';
import '../models/wallet_model.dart';

final walletRemoteDataSourceProvider = Provider<WalletRemoteDataSource>((ref) {
  return WalletRemoteDataSource(ref.watch(apiClientProvider).dio);
});

final RegExp _launchAddress = RegExp(r'^0x[0-9a-f]{40}$');

/// Thrown only when the upgrade POST itself receives HTTP 409 with body
/// `ok == false` and nested `error.code == 'TAGGED_KEY_UPGRADE_STATION_OWNER'`.
/// Never thrown for preflight GETs, malformed envelopes, top-level `code`,
/// `422`, timeouts, lost replies, `429`, `5xx`, or message prose.
class TaggedKeyUpgradePostRefusedException implements Exception {
  final String code;
  final int statusCode;

  const TaggedKeyUpgradePostRefusedException({
    required this.code,
    required this.statusCode,
  });
}

class WalletRemoteDataSource {
  // A client belongs to the network it was constructed for. Reject a stale
  // client instead of signing for one network and relaying to another.
  void _requireActiveDomain() {
    if (networkProfileProblem(AppNetwork.active) != null ||
        _signingDomain != TransferSigningDomain.configured) {
      throw StateError('Network changed. Reopen the wallet and try again.');
    }
  }

  /// Reward records read per request: the most the public edge and the node
  /// allow.
  static const creditPageSize = 100;

  final Dio _dio;
  final String mainnetGenesisHash;
  final TransferSigningDomain _signingDomain;
  final WalletSetupService _walletSetup = WalletSetupService();

  /// [signingDomain] defaults to the active network's (read when this data
  /// source is built; a network switch restarts the app).
  WalletRemoteDataSource(
    this._dio, {
    TransferSigningDomain? signingDomain,
    this.mainnetGenesisHash = AppNetwork.mainnetGenesis,
  }) : _signingDomain = signingDomain ?? TransferSigningDomain.configured;

  /// Balance and total earned from the public read
  /// `GET /public/balance/0x<40 hex>` (backend#30, #34).
  ///
  /// The answer is `{ address, balance, height, earned }`: balance and earned
  /// are integer base-unit strings, `earned` may be null. A 404 means public
  /// reads are switched off and a 429 means the API is busy; both return a
  /// wallet with no balance rather than a stand-in zero. Any other failure is
  /// thrown for the repository to map.
  Future<WalletModel> getWallet(String address) async {
    final rawHex = addressRawHex(address);
    final chainAddress = '0x$rawHex';
    WalletModel withoutBalance(BalanceAvailability availability) => WalletModel(
      address: address,
      balance: null,
      balanceAvailability: availability,
    );

    final Response<dynamic> response;
    try {
      response = await _dio.get(ApiConstants.publicBalance(rawHex));
    } on DioException catch (e) {
      switch (e.response?.statusCode) {
        case 404:
          return withoutBalance(BalanceAvailability.unavailable);
        case 429:
          return withoutBalance(BalanceAvailability.busy);
      }
      rethrow;
    }

    final payload = response.data;
    if (payload is! Map) {
      return withoutBalance(BalanceAvailability.unavailable);
    }
    final reported = payload['address'];
    final balance = _chainRewardAmount(payload['balance']);
    // An answer for a different address, or with no usable balance, is
    // not this wallet's balance.
    if (reported is! String ||
        reported.toLowerCase() != chainAddress ||
        balance == null) {
      return withoutBalance(BalanceAvailability.unavailable);
    }
    final height = payload['height'];
    return WalletModel(
      address: address,
      balance: balance,
      height: height is int && height >= 0 ? height : null,
      earnedBalanceTotal: _chainRewardAmount(payload['earned']),
    );
  }

  /// One page of history for [address], starting at [offset].
  ///
  /// Only what the backend reports is kept: a missing amount, recipient,
  /// status or timestamp stays null. Schema v2 uses explicit directions and
  /// decimal strings; only legacy history derives direction from the sender.
  Future<TransactionPage> getTransactions(
    String address, {
    int offset = 0,
    int limit = 20,
    String? creditAfter,
    CancelToken? cancelToken,
  }) async {
    final response = await _dio.get(
      ApiConstants.walletTransactions(
        address,
        offset: offset,
        limit: limit,
        creditLimit: creditPageSize,
        creditAfter: creditAfter,
      ),
      cancelToken: cancelToken,
    );
    // An answer with no list in it is a failed read, not an empty history.
    if (!_hasHistoryList(response.data)) {
      throw StateError('Wallet history answer has no transaction list');
    }
    final list = _extractList(response.data);
    final meta = response.data is Map
        ? Map<String, dynamic>.from(response.data as Map)
        : const <String, dynamic>{};

    final version2 = meta['schemaVersion'] == 2;
    // A reward row in `items` must pass the same paid-credit gate as
    // `creditItems`, so an unpaid or malformed reward never renders; its
    // eventId also claims the reward so `creditItems` cannot repeat it.
    final itemRewardIds = <String>{};
    final items = list
        .whereType<Map>()
        .map(Map<String, dynamic>.from)
        .where((e) {
          if (!version2 || !_isRewardKind(e['kind'])) return true;
          if (!_paidCredit(e, address)) return false;
          return itemRewardIds.add(e['eventId'] as String);
        })
        .map((e) => _normalizeTransaction(e, address, version2: version2))
        .map(TransactionModel.fromJson)
        .toList();

    final creditIds = <String>{};
    final credits = version2 && meta['creditItems'] is List
        ? (meta['creditItems'] as List)
              .whereType<Map>()
              .map(Map<String, dynamic>.from)
              .where(
                (e) =>
                    _paidCredit(e, address) &&
                    !itemRewardIds.contains(e['eventId']) &&
                    creditIds.add(e['eventId'] as String),
              )
              .map(
                (e) => TransactionModel.fromJson(
                  _normalizeTransaction(e, address, version2: true),
                ),
              )
              .toList()
        : <TransactionModel>[];
    final complete = meta['complete'];
    return TransactionPage(
      items: items,
      credits: credits,
      creditNextCursor: version2 ? _nonEmpty(meta['creditNextCursor']) : null,
      offset: _readOptionalInt(meta['offset']) ?? offset,
      limit: _readOptionalInt(meta['limit']) ?? limit,
      complete: complete is bool ? complete : null,
      windowStartHeight: _readOptionalInt(meta['windowStartHeight']),
      totalInWindow: _readOptionalInt(meta['totalInWindow']),
    );
  }

  /// Chain account nonce for [address] from `GET /wallet/:address/nonce`.
  ///
  /// Owner-bound since backend#1199: the JWT `sub` must equal [address] or
  /// the backend answers 403.
  Future<String> getAccountNonce(String address) async {
    _requireActiveDomain();
    if (_signingDomain.networkId == 'mainnet') {
      final verified = await getTransferFee(address);
      if (verified.nonce == null) {
        throw StateError('Could not confirm the Mainnet account nonce.');
      }
      return verified.nonce!;
    }
    final response = await _dio.get(ApiConstants.walletAccountNonce(address));
    final payload = _unwrapMap(response.data);
    final nonce = payload['nonce']?.toString() ?? '';
    if (!RegExp(r'^\d+$').hasMatch(nonce)) {
      throw StateError('Backend returned no usable account nonce');
    }
    return nonce;
  }

  /// The network fee from the same owner-bound nonce answer. The edge admits
  /// only a lowercase address and no query here.
  Future<TransferFeeQuote> getTransferFee(String address) async {
    _requireActiveDomain();
    final response = await _dio.get(
      ApiConstants.walletAccountNonce(address.trim().toLowerCase()),
    );
    _requireActiveDomain();
    final payload = _unwrapMap(response.data);
    if (_signingDomain.networkId == 'mainnet') {
      return TransferFeeQuote.fromMainnetResponse(
        payload,
        owner: address.trim().toLowerCase(),
        expectedBlockOne: mainnetGenesisHash,
      );
    }
    return TransferFeeQuote.fromNonceResponse(payload);
  }

  Future<String> _reviewedNonce(
    String sender,
    String amount,
    TransferFeeQuote? reviewed,
  ) async {
    _requireActiveDomain();
    if (_signingDomain.networkId != 'mainnet') return getAccountNonce(sender);
    if (reviewed == null ||
        reviewed.blockOne == null ||
        reviewed.address != sender) {
      throw StateError('A fresh Mainnet fee review is required.');
    }
    final current = await getTransferFee(sender);
    if (!current.confirms(reviewed) ||
        BigInt.parse(amount) + current.baseUnits! > current.spendable!) {
      throw StateError(
        'Wallet, balance or fee changed. Review the transfer again.',
      );
    }
    return current.nonce!;
  }

  /// The block this wallet's chain history puts [hash] in, or null if it isn't
  /// in the newest page. History is newest first, so a just-included send is at
  /// the top. Deliberately not [getTransactions]: only the transactions matter
  /// here, so it asks for no reward records.
  Future<int?> findIncludedBlock(String address, String hash) async {
    final response = await _dio.get(
      ApiConstants.walletTransactions(
        address.trim().toLowerCase(),
        offset: 0,
        limit: 50,
      ),
    );
    String canonical(Object? id) =>
        id.toString().trim().toLowerCase().replaceFirst('0x', '');
    final wanted = canonical(hash);
    for (final row in _extractList(response.data).whereType<Map>()) {
      if (canonical(row['txId']) == wanted) {
        return _readOptionalInt(row['blockHeight']);
      }
    }
    return null;
  }

  /// Submits a client-signed transparent transfer (backend#1197).
  ///
  /// [amountBaseUnits] is an integer base-unit string (see `wrf_units.dart`).
  /// The addresses are lowercased once and the same strings are signed and
  /// posted, because core4 hashes them as strings. The memo is not part of
  /// the signed contract and the backend does not relay it, so none is sent.
  Future<Map<String, dynamic>> sendTransaction({
    required String from,
    required String to,
    required String amountBaseUnits,
    required Ed25519TransferSigner signer,
    Future<void> Function(String nonce)? onBeforeSubmit,
    TransferFeeQuote? reviewedFee,
  }) async {
    final sender = from.trim().toLowerCase();
    final recipient = to.trim().toLowerCase();
    if (!_launchAddress.hasMatch(sender) ||
        !_launchAddress.hasMatch(recipient)) {
      throw ArgumentError('from and to must be 0x-prefixed chain addresses');
    }
    final signerAddress = _walletSetup.chainAddressFromEd25519(
      signer.publicKey,
    );
    if (signerAddress != sender) {
      throw StateError('Signing key does not control the sending address');
    }

    final nonce = await _reviewedNonce(sender, amountBaseUnits, reviewedFee);
    _requireActiveDomain();
    final body = await buildSignedTransferBody(
      signer: signer,
      domain: _signingDomain,
      from: sender,
      to: recipient,
      amountBaseUnits: amountBaseUnits,
      nonce: nonce,
    );
    _requireActiveDomain();
    if (_signingDomain.networkId == 'mainnet') {
      await _reviewedNonce(sender, amountBaseUnits, reviewedFee);
    }
    _requireActiveDomain();
    await onBeforeSubmit?.call(nonce);
    _requireActiveDomain();
    final response = await _dio.post(
      ApiConstants.walletSend,
      data: body,
      options: Options(extra: {'noRetry': true, 'noAuthRetry': true}),
    );
    return Map<String, dynamic>.from(response.data as Map);
  }

  /// Reads an account's post-quantum hybrid key status from
  /// `GET /api/wallet/:address/tagged-key` (`core4` `pq_hybrid_sig_v1`, Stage 2D).
  Future<TaggedKeyStatus> getTaggedKeyStatus(String address) async {
    final canonical = address.trim().toLowerCase();
    if (!_launchAddress.hasMatch(canonical)) {
      throw ArgumentError('address must be a 0x-prefixed chain address');
    }
    final response = await _dio.get(
      ApiConstants.walletTaggedKeyStatus(canonical),
    );
    final status = TaggedKeyStatus.fromJson(_unwrapMap(response.data));
    if (status.address.toLowerCase() != canonical) {
      throw const FormatException('Signing status belongs to another wallet');
    }
    return status;
  }

  /// Submits a dual-authorized `TransactionType::TaggedKeyUpgrade` payload
  /// upgrading a classical Ed25519 account to [account]'s hybrid PQ key.
  ///
  /// [stationOwnerAcknowledged] must be true: the calling screen checked that
  /// the account owns no station and showed [pqUpgradeStationNotice]. Managing
  /// stations with an upgraded account is coming in a later release.
  ///
  /// [allowlistAcknowledged] and [nodeBondAcknowledged] must be true: the
  /// calling screen showed [pqUpgradeAllowlistNotice] and
  /// [pqUpgradeNodeBondNotice] and the person ticked
  /// [pqUpgradeAllowlistConfirmLabel] and [pqUpgradeNodeBondConfirmLabel]. An
  /// upgraded account cannot change its existing send allowlist yet, and the
  /// upgrade is refused while the account owns a node bond.
  ///
  /// Any acknowledgement that is false refuses before any request.
  Future<Map<String, dynamic>> submitTaggedKeyUpgrade({
    required String address,
    required HybridPqAccount account,
    required bool stationOwnerAcknowledged,
    required bool allowlistAcknowledged,
    required bool nodeBondAcknowledged,
  }) async {
    if (!stationOwnerAcknowledged) {
      throw StateError(
        'Show the station-owner notice and get confirmation before upgrading',
      );
    }
    if (!allowlistAcknowledged) {
      throw StateError(
        'Show the send-allowlist notice and get confirmation before upgrading',
      );
    }
    if (!nodeBondAcknowledged) {
      throw StateError(
        'Show the node-bond notice and get confirmation before upgrading',
      );
    }
    final canonical = address.trim().toLowerCase();
    if (!_launchAddress.hasMatch(canonical)) {
      throw ArgumentError('address must be a 0x-prefixed chain address');
    }
    if (account.classicalAddress != canonical) {
      throw StateError(
        'Hybrid PQ account does not match the upgrading address',
      );
    }
    _requireActiveDomain();
    final status = await getTaggedKeyStatus(canonical);
    _requireActiveDomain();
    if (!status.featureActiveAtNextHeight) {
      throw StateError(
        'Post-quantum account upgrades are not active on this network yet',
      );
    }
    if (status.upgraded || status.classicalDisabled) {
      throw StateError('Account is already upgraded to post-quantum signing');
    }
    final payload = await buildClassicalToHybridUpgradePayload(
      chainId: _signingDomain.chainId,
      networkId: _signingDomain.networkId,
      accountAddress: canonical,
      nonce: BigInt.from(status.nextNonce),
      account: account,
    );
    _requireActiveDomain();
    try {
      final response = await _dio.post(
        ApiConstants.walletTaggedKeyUpgrade,
        data: payload,
        options: Options(extra: {'noRetry': true, 'noAuthRetry': true}),
      );
      return Map<String, dynamic>.from(response.data as Map);
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      final code = DioErrorMapper.extractNestedEnvelopeRefusalCode(e);
      if (e.type == DioExceptionType.badResponse &&
          status == 409 &&
          code == definitePqUpgradeRefusalCode) {
        throw TaggedKeyUpgradePostRefusedException(
          code: code!,
          statusCode: status!,
        );
      }
      rethrow;
    }
  }

  /// Submits a hybrid PQ (`tagged_key_auth`) transparent transfer for an
  /// upgraded or native `addr_v2` post-quantum wallet (Stage 2D).
  Future<Map<String, dynamic>> sendHybridPqTransaction({
    required String from,
    required String to,
    required String amountBaseUnits,
    required HybridPqAccount account,
    Future<void> Function(String nonce)? onBeforeSubmit,
    TransferFeeQuote? reviewedFee,
  }) async {
    final sender = from.trim().toLowerCase();
    final recipient = to.trim().toLowerCase();
    if (!_launchAddress.hasMatch(sender) ||
        !_launchAddress.hasMatch(recipient)) {
      throw ArgumentError('from and to must be 0x-prefixed chain addresses');
    }
    if (account.classicalAddress != sender && account.addrV2 != sender) {
      throw StateError(
        'Hybrid PQ account does not control the sending address',
      );
    }
    _requireActiveDomain();
    final nonce = await _reviewedNonce(sender, amountBaseUnits, reviewedFee);
    _requireActiveDomain();
    final body = await buildHybridSignedTransfer(
      chainId: _signingDomain.chainId,
      networkId: _signingDomain.networkId,
      from: sender,
      to: recipient,
      amountBaseUnits: int.parse(amountBaseUnits),
      nonce: int.parse(nonce),
      account: account,
    );
    _requireActiveDomain();
    if (_signingDomain.networkId == 'mainnet') {
      await _reviewedNonce(sender, amountBaseUnits, reviewedFee);
    }
    _requireActiveDomain();
    await onBeforeSubmit?.call(nonce);
    _requireActiveDomain();
    final response = await _dio.post(
      ApiConstants.walletSend,
      data: body,
      options: Options(extra: {'noRetry': true, 'noAuthRetry': true}),
    );
    return Map<String, dynamic>.from(response.data as Map);
  }

  Future<String> generateStealthAddress(String recipientAddress) async {
    final response = await _dio.post(
      ApiConstants.walletStealthAddress,
      data: {'recipientAddress': recipientAddress},
    );
    final data = _unwrapMap(response.data);
    final stealth = data['stealthAddress']?.toString();
    if (stealth == null || stealth.isEmpty) {
      throw StateError('Backend returned no stealth address');
    }
    return stealth;
  }

  Future<Map<String, dynamic>> sendPrivateTransaction({
    required String from,
    required String to,
    required String amount,
    required String privacyLevel,
    String? memo,
  }) async {
    final response = await _dio.post(
      ApiConstants.walletSendPrivate,
      data: {
        'from': from,
        'to': to,
        'amount': amount,
        'privacyLevel': privacyLevel,
        // ignore: use_null_aware_elements
        if (memo != null) 'memo': memo,
      },
    );
    return response.data as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> sponsorGas({
    required String walletAddress,
    required Map<String, dynamic> userOp,
  }) async {
    final response = await _dio.post(
      ApiConstants.gasSponsor,
      data: {'walletAddress': walletAddress, 'userOp': userOp},
    );
    return response.data as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> submitUserOp({
    required Map<String, dynamic> userOp,
  }) async {
    final response = await _dio.post(
      ApiConstants.submitUserOp,
      data: {'userOp': userOp},
    );
    return response.data as Map<String, dynamic>;
  }

  Map<String, dynamic> _unwrapMap(dynamic payload) {
    dynamic current = payload;

    while (current is Map) {
      final map = Map<String, dynamic>.from(current);
      if (map['success'] == false || map['ok'] == false) {
        throw StateError('Wallet API reported a failed request.');
      }
      final nested = map['data'];
      if (nested is Map) {
        current = nested;
        continue;
      }
      return map;
    }

    throw StateError('Expected wallet API response to be an object.');
  }

  static bool _hasHistoryList(dynamic payload) {
    if (payload is List) return true;
    if (payload is! Map) return false;
    return const ['items', 'transactions', 'data'].any((key) {
      final candidate = payload[key];
      return candidate is List || _hasHistoryList(candidate);
    });
  }

  List<dynamic> _extractList(dynamic payload) {
    if (payload is List) return payload;
    if (payload is! Map) return const <dynamic>[];

    final map = Map<String, dynamic>.from(payload);
    for (final key in const ['items', 'transactions', 'data']) {
      final candidate = map[key];
      if (candidate is List) return candidate;
      if (candidate is Map) {
        final nested = _extractList(candidate);
        if (nested.isNotEmpty) return nested;
      }
    }

    return const <dynamic>[];
  }

  Map<String, dynamic> _normalizeTransaction(
    Map<String, dynamic> json,
    String ownAddress, {
    bool version2 = false,
  }) {
    final from = json['from']?.toString() ?? '';
    final amount = version2
        ? json['amountBaseUnits']
        : json['value'] ?? json['amount'];
    return <String, dynamic>{
      'hash': json['hash'] ?? json['txHash'] ?? json['txId'] ?? '',
      'eventId': version2 ? _nonEmpty(json['eventId']) : null,
      'settlement': version2 ? _nonEmpty(json['settlement']) : null,
      'blockNumber': _readInt(json['blockNumber'] ?? json['blockHeight']),
      'timestamp': _nonEmpty(json['timestamp'] ?? json['createdAt']),
      'from': from,
      'to': _nonEmpty(json['to']),
      'value': version2
          ? _historyAmount(amount)
          : amount == null
          ? null
          : _normalizeAmount(amount),
      'fee': _normalizeAmount(json['fee']),
      'memo': json['memo']?.toString() ?? '',
      'status': _nonEmpty(json['status']),
      'type':
          (version2 ? json['kind']?.toString() : null) ??
          json['type']?.toString() ??
          json['tx_type']?.toString() ??
          json['token']?.toString() ??
          (version2 ? 'unknown' : 'transfer'),
      'direction': version2
          ? switch (json['direction']) {
              'received' => 'incoming',
              'sent' => 'outgoing',
              'self' => 'self',
              _ => 'unknown',
            }
          : _direction(json['direction'], from, ownAddress),
    };
  }

  static String? _historyAmount(dynamic value) {
    if (value is! String ||
        !RegExp(r'^(0|[1-9][0-9]{0,38})$').hasMatch(value)) {
      return null;
    }
    return BigInt.parse(value) <= (BigInt.one << 128) - BigInt.one
        ? value
        : null;
  }

  static bool _isRewardKind(dynamic kind) =>
      kind == 'weather_reward' || kind == 'forecast_reward';

  static bool _paidCredit(Map<String, dynamic> e, String address) {
    final amount = _historyAmount(e['amountBaseUnits']);
    final id = e['eventId'];
    final kind = e['kind'];
    final prefix = kind == 'weather_reward'
        ? 'contribution:'
        : kind == 'forecast_reward'
        ? 'forecast:'
        : null;
    return prefix != null &&
        id is String &&
        id.startsWith(prefix) &&
        id.length > prefix.length &&
        e['settlement'] == 'paid' &&
        e['direction'] == 'received' &&
        e['to'] is String &&
        _canonicalAddress(e['to'] as String) == _canonicalAddress(address) &&
        amount != null &&
        BigInt.parse(amount) > BigInt.zero;
  }

  /// The legacy backend does not send a direction, so it is derived: the wallet sent
  /// it when the sender is the wallet's own address, and otherwise it was
  /// received (the history lists only transactions touching this address).
  /// With no sender at all the direction is unknown, never assumed.
  static String _direction(dynamic explicit, String from, String ownAddress) {
    final stated = explicit?.toString();
    if (stated == 'incoming' || stated == 'outgoing') return stated!;
    if (from.trim().isEmpty) return 'unknown';
    return _canonicalAddress(from) == _canonicalAddress(ownAddress)
        ? 'outgoing'
        : 'incoming';
  }

  /// Case-insensitive, `0x`-lowercase form for comparing chain addresses.
  static String _canonicalAddress(String address) {
    final lower = address.trim().toLowerCase();
    return lower.startsWith('0x') ? lower : '0x$lower';
  }

  static String? _nonEmpty(dynamic value) {
    final text = value?.toString().trim();
    return (text == null || text.isEmpty) ? null : text;
  }

  static int? _readOptionalInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }

  String _normalizeAmount(dynamic value) {
    if (value == null) return '0';

    final raw = value.toString().trim().replaceAll(',', '');
    if (raw.isEmpty) return '0';

    final match = RegExp(r'-?\d+(?:\.\d+)?').firstMatch(raw);
    return match?.group(0) ?? '0';
  }

  String? _chainRewardAmount(dynamic value) {
    if (value is! String && value is! int) return null;
    final raw = value.toString();
    return RegExp(r'^(0|[1-9][0-9]{0,38})$').hasMatch(raw) ? raw : null;
  }

  int _readInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(_normalizeAmount(value)) ?? 0;
  }
}
