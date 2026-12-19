import '../../../../core/utils/wrf_units.dart';

/// What the phone knows about the network fee for a transfer.
enum TransferFeeState {
  /// The network stated the fee. It may be zero.
  known,

  /// A legacy Testnet response has no fee field. Mainnet refuses this case.
  notReported,

  /// The read failed or its fee field can't be trusted. Send stops.
  unknown,
}

/// The network fee, read from the `transfer_fee` field of
/// `GET /wallet/<address>/nonce`, in the shape core4 uses on `/network/info`.
///
/// The client never declares a fee. As on the web, the signed body is
/// from|to|amount|nonce and the node declares and enforces the fee. This only
/// decides what the user is shown and how much balance a send must leave.
class TransferFeeQuote {
  const TransferFeeQuote._(
    this.state,
    this.baseUnits,
    this.scheduled, {
    this.address,
    this.nonce,
    this.blockOne,
    this.nextHeight,
    this.spendable,
  });

  // Transient authenticated review. This is never persisted or sent to telemetry.
  final String? address;
  final String? nonce;
  final String? blockOne;
  final int? nextHeight;
  final BigInt? spendable;

  static String? _pin(Object? raw) {
    if (raw is! String || !RegExp(r'^(?:0x)?[0-9a-fA-F]{64}$').hasMatch(raw)) {
      return null;
    }
    final h = raw.substring(raw.length - 64).toLowerCase();
    return RegExp(r'^0+$').hasMatch(h) ? null : h;
  }

  factory TransferFeeQuote.fromMainnetResponse(
    Map<String, dynamic> response, {
    required String owner,
    required String expectedBlockOne,
  }) {
    final chain = response['chain'];
    final nonce = response['nonce'];
    final fee = response['transfer_fee'];
    final balance = response['spendable_base_units'];
    final pin = _pin(expectedBlockOne);
    if (response['ok'] == false ||
        response['success'] == false ||
        pin == null ||
        chain is! Map ||
        chain['chainId'] != '111' ||
        chain['networkId'] != 'mainnet' ||
        _pin(chain['genesisHash']) != pin ||
        !RegExp(r'^0x[a-f0-9]{40}$').hasMatch(owner) ||
        response['address'] != owner ||
        nonce is! String ||
        !RegExp(r'^(0|[1-9][0-9]{0,19})$').hasMatch(nonce) ||
        BigInt.parse(nonce) > BigInt.parse('18446744073709551615') ||
        balance is! String ||
        !RegExp(r'^(0|[1-9][0-9]{0,15})$').hasMatch(balance) ||
        BigInt.parse(balance) > BigInt.from(2100000000000000) ||
        fee is! Map ||
        fee['feature'] != 'transfer_fee_burn' ||
        fee['burned'] != true ||
        fee['next_height'] is! int ||
        (fee['next_height'] as int) < 2 ||
        fee['active'] is! bool ||
        fee['scheduled'] != fee['active'] ||
        fee['sponsorable'] != fee['active'] ||
        fee['base_units'] != (fee['active'] == true ? '5000' : '0')) {
      return unknown;
    }
    return TransferFeeQuote._(
      TransferFeeState.known,
      BigInt.parse(fee['base_units'] as String),
      false,
      address: owner,
      nonce: nonce,
      blockOne: pin,
      nextHeight: fee['next_height'] as int,
      spendable: BigInt.parse(balance),
    );
  }

  bool confirms(TransferFeeQuote reviewed) =>
      isStated &&
      reviewed.isStated &&
      blockOne != null &&
      blockOne == reviewed.blockOne &&
      address == reviewed.address &&
      nonce == reviewed.nonce &&
      baseUnits == reviewed.baseUnits &&
      spendable == reviewed.spendable &&
      nextHeight! >= reviewed.nextHeight!;

  /// A fee in force now, or zero with [scheduled] when one starts later.
  factory TransferFeeQuote.known(BigInt baseUnits, {bool scheduled = false}) =>
      TransferFeeQuote._(TransferFeeState.known, baseUnits, scheduled);

  static const TransferFeeQuote notReported = TransferFeeQuote._(
    TransferFeeState.notReported,
    null,
    false,
  );

  static const TransferFeeQuote unknown = TransferFeeQuote._(
    TransferFeeState.unknown,
    null,
    false,
  );

  /// Reads the fee from a nonce answer. A missing field is [notReported]; a
  /// present field that doesn't match the contract is [unknown], never zero.
  factory TransferFeeQuote.fromNonceResponse(Map<String, dynamic> response) {
    if (!response.containsKey('transfer_fee')) return notReported;
    final fee = response['transfer_fee'];
    if (fee is! Map) return unknown;
    final active = fee['active'], scheduled = fee['scheduled'];
    final raw = fee['base_units'];
    if (active is! bool ||
        scheduled is! bool ||
        raw is! String ||
        !RegExp(r'^(0|[1-9][0-9]{0,18})$').hasMatch(raw)) {
      return unknown;
    }
    final units = BigInt.parse(raw);
    // An active fee of zero, or an inactive fee with a figure, contradicts
    // core4's contract, so neither is believed.
    if ((active && !scheduled) || active != (units > BigInt.zero)) {
      return unknown;
    }
    return TransferFeeQuote.known(units, scheduled: scheduled && !active);
  }

  final TransferFeeState state;
  final BigInt? baseUnits;

  /// No fee applies now, but the chain has one scheduled.
  final bool scheduled;

  /// What a send must keep back, or null when Send has to stop.
  BigInt? get reserveBaseUnits => switch (state) {
    TransferFeeState.known => baseUnits,
    TransferFeeState.notReported => BigInt.zero,
    TransferFeeState.unknown => null,
  };

  /// True when the figure comes from the network, not from its absence.
  bool get isStated => state == TransferFeeState.known;

  String get label => switch (state) {
    TransferFeeState.known when baseUnits! > BigInt.zero =>
      'Network fee: ${wrfBaseUnitsToDisplay(baseUnits.toString())} WRF (burned)',
    TransferFeeState.known =>
      scheduled
          ? 'Network fee: none yet (a fee is scheduled)'
          : 'Network fee: none',
    TransferFeeState.notReported => 'Network fee: none reported by the network',
    TransferFeeState.unknown => kNetworkFeeUnavailable,
  };
}

/// Shown when a fee can't be read; Send stays stopped until it can.
const String kNetworkFeeUnavailable = 'Network fee unavailable — try again';
