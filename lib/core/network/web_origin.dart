import 'app_network.dart';

/// Dedicated website origins for the two public chains. The apex changes
/// network at launch. Never fall back to that address or use an API host.
Uri? get activeWebOrigin {
  final active = AppNetwork.active;
  return switch ((active.network, active.chainId)) {
    (WrfNetwork.testnet, '888') => Uri.https('testnet.wrfcoin.com'),
    (WrfNetwork.mainnet, '111') => Uri.https('mainnet.wrfcoin.com'),
    _ => null,
  };
}
