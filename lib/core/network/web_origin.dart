import 'app_network.dart';

/// Dedicated website origins for the two public chains. The apex changes
/// network at launch. Never fall back to that address or use an API host.
Uri? get activeWebOrigin => webOriginFor(AppNetwork.active);

/// Unknown chain pairs cannot be handed to either website.
Uri? webOriginFor(NetworkProfile profile) {
  return switch ((profile.network, profile.chainId)) {
    (WrfNetwork.testnet, '888') => Uri.https('testnet.wrfcoin.com'),
    (WrfNetwork.mainnet, '111') => Uri.https('mainnet.wrfcoin.com'),
    _ => null,
  };
}
