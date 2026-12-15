import '../../core/network/app_network.dart';

/// Chain identity shared by transfers, station actions and wallet login.
/// Release and profile compilation requires an explicit chain define on every platform.
class TransferSigningDomain {
  const TransferSigningDomain({required this.chainId, required this.networkId});

  final String chainId;
  final String networkId;

  /// The active network's chain identity (see [AppNetwork]): testnet
  /// (`WRFCOIN_CHAIN_ID`, "testnet") or mainnet (`MAINNET_CHAIN_ID`,
  /// "mainnet"). Release and profile builds must define `WRFCOIN_CHAIN_ID`.
  static TransferSigningDomain get configured {
    final p = AppNetwork.active;
    assert(p.chainId != '', 'WRFCOIN_CHAIN_ID is required for release and profile builds');
    return TransferSigningDomain(chainId: p.chainId, networkId: p.networkId);
  }

  @override
  bool operator ==(Object other) =>
      other is TransferSigningDomain &&
      other.chainId == chainId &&
      other.networkId == networkId;

  @override
  int get hashCode => Object.hash(chainId, networkId);
}
