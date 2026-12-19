import 'dart:convert';
import 'dart:io';

import 'package:wrfcoin_mobile/core/network/app_network.dart';
import 'package:wrfcoin_mobile/services/crypto/pressure_profile.dart';

const receiptNetworks = NetworkCatalog(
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
  defaultNetwork: WrfNetwork.mainnet,
);

Future<PressureWorkReceipt> verifiedExample() async {
  final item = jsonDecode(
    File('test/fixtures/observation-wire.json').readAsStringSync(),
  );
  final c = item['commit']['commit_id'] as String;
  final signature = item['reveal']['compute_receipt'];
  return (await PressureWorkReceipt.verify(
    response: {
      'computeReceipt': signature,
      'pressureProfile': item['profile'],
      'commitHash': c,
      'submissionId': c,
    },
    commitId: c,
    pressureHpa: item['raw_hpa'] as double,
    workerPin: signature['worker_id'] as String,
  ))!;
}
