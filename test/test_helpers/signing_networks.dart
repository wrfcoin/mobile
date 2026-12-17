import 'package:wrfcoin_mobile/core/network/app_network.dart';

const signingNetworks = NetworkCatalog(
  testnet: NetworkProfile(
    network: WrfNetwork.testnet,
    chainId: '888',
    apiBaseUrl: 'https://testnet.example.org/api',
  ),
  mainnet: NetworkProfile(
    network: WrfNetwork.mainnet,
    chainId: '111',
    apiBaseUrl: 'https://mainnet.example.org/api',
  ),
  defaultNetwork: WrfNetwork.testnet,
);
