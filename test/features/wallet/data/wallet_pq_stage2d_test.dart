import 'package:cryptography/cryptography.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wrfcoin_mobile/core/network/app_network.dart';
import 'package:wrfcoin_mobile/features/wallet/data/datasources/wallet_remote_datasource.dart';
import 'package:wrfcoin_mobile/features/wallet/domain/pq_upgrade_notice.dart';
import 'package:wrfcoin_mobile/services/crypto/pq_hybrid.dart';
import 'package:wrfcoin_mobile/services/crypto/signed_transfer.dart';
import 'package:wrfcoin_mobile/services/crypto/transparent_transfer_authorization.dart';

import '../../../test_helpers/signing_networks.dart';

class _PqRecorder {
  final List<RequestOptions> requests = <RequestOptions>[];
  bool featureActive = true;
  bool upgraded = false;
  int nextNonce = 0;

  Dio dio() {
    final dio = Dio();
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          requests.add(options);
          if (options.method == 'GET' && options.path.endsWith('/tagged-key')) {
            final addr = options.path.split('/')[2];
            handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: <String, dynamic>{
                  'success': true,
                  'data': <String, dynamic>{
                    'address': addr,
                    'next_height': 52100,
                    'feature_active_at_next_height': featureActive,
                    'next_nonce': nextNonce,
                    'generation': upgraded ? 1 : 0,
                    'upgraded': upgraded,
                    'suite_tag': upgraded ? 16 : null,
                    'suite_name': upgraded ? 'HybridEd25519MlDsa65' : null,
                    'key_id': upgraded ? 'aa' * 32 : null,
                    'classical_disabled': upgraded,
                  },
                },
              ),
            );
            return;
          }
          if (options.method == 'GET' && options.path.endsWith('/nonce')) {
            handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: <String, dynamic>{
                  'address': options.path.split('/')[2],
                  'nonce': '3',
                  'spendable_base_units': '600000000',
                  'chain': {
                    'chainId': '111',
                    'networkId': 'mainnet',
                    'genesisHash': 'ba' * 32,
                  },
                  'transfer_fee': {
                    'active': true,
                    'scheduled': true,
                    'sponsorable': true,
                    'base_units': '5000',
                    'burned': true,
                    'feature': 'transfer_fee_burn',
                    'next_height': 62205,
                  },
                },
              ),
            );
            return;
          }
          if (options.method == 'POST' &&
              options.path == '/wallet/tagged-key/upgrade') {
            handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 202,
                data: const <String, dynamic>{
                  'hash': 'pq-upgrade-mobile-1',
                  'suite_tag': 16,
                  'suite_name': 'HybridEd25519MlDsa65',
                  'status': 'submitted',
                  'settled': false,
                },
              ),
            );
            return;
          }
          if (options.method == 'POST' && options.path == '/wallet/send') {
            handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 202,
                data: const <String, dynamic>{
                  'hash': 'pq-send-mobile-1',
                  'status': 'submitted',
                  'settled': false,
                },
              ),
            );
            return;
          }
          handler.resolve(
            Response(
              requestOptions: options,
              statusCode: 404,
              data: const <String, dynamic>{'error': 'not found'},
            ),
          );
        },
      ),
    );
    return dio;
  }
}

void main() {
  const mnemonic =
      'abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about';
  const to = '0x2222222222222222222222222222222222222222';
  const domain = TransferSigningDomain(chainId: '888', networkId: 'testnet');

  tearDown(AppNetwork.debugReset);
  for (final network in WrfNetwork.values) {
    final active = signingNetworks.profile(network)!;
    final other = signingNetworks.profile(
      network == WrfNetwork.mainnet ? WrfNetwork.testnet : WrfNetwork.mainnet,
    )!;

    test(
      'picker binds both upgrade proofs and both hybrid suites to ${network.name}',
      () async {
        AppNetwork.debugOverride(signingNetworks, saved: network.name);
        final recorder = _PqRecorder();
        // Deliberately use the production constructor without a domain override.
        final ds = WalletRemoteDataSource(
          recorder.dio(),
          mainnetGenesisHash: 'ba' * 32,
        );
        for (final suite in HybridPqSuite.values) {
          final account = await HybridPqAccount.deriveFromMnemonic(
            mnemonic,
            suite: suite,
          );
          addTearDown(account.destroy);
          final from = account.classicalAddress;
          await ds.submitTaggedKeyUpgrade(
            address: from,
            account: account,
            stationOwnerAcknowledged: true,
            allowlistAcknowledged: true,
            nodeBondAcknowledged: true,
          );
          final upgrade = recorder.requests.last.data as Map<String, Object>;
          final pk = pqHexToBytes(upgrade['new_public_key'] as String);
          final proof = pqHexToBytes(
            upgrade['new_key_pop_signature'] as String,
          );
          final authorization = Signature(
            pqHexToBytes(upgrade['current_auth_signature'] as String),
            publicKey: SimplePublicKey(
              account.ed25519PublicKey,
              type: KeyPairType.ed25519,
            ),
          );
          final quote = active.isMainnet ? await ds.getTransferFee(from) : null;
          await ds.sendHybridPqTransaction(
            reviewedFee: quote,
            from: from,
            to: to,
            amountBaseUnits: '150000000',
            account: account,
          );
          final body = recorder.requests.last.data as Map<String, Object>;
          expect(body.containsKey('auth_signature'), isFalse);
          final tagged = body[taggedKeyAuthMember] as Map<String, String>;
          expect(pqHexToBytes(tagged['public_key']!), orderedEquals(pk));
          final sig = pqHexToBytes(tagged['signature']!);
          for (final chain in [active.chainId, other.chainId]) {
            for (final name in [active.networkId, other.networkId]) {
              final valid = chain == active.chainId && name == active.networkId;
              final current = upgradeCurrentAuthMessage(
                chainId: chain,
                networkId: name,
                account: parseAddress20(from),
                nonce: BigInt.zero,
                currentSuite: CryptoSuiteId.ed25519,
                newTaggedPublicKey: pk,
              );
              expect(
                await Ed25519().verify(current, signature: authorization),
                valid,
              );
              final pop = upgradeNewPopMessage(
                chainId: chain,
                networkId: name,
                account: parseAddress20(from),
                nonce: BigInt.zero,
                newTaggedPublicKey: pk,
              );
              expect(
                await verifyHybridTaggedSignature(
                  taggedPublicKey: pk,
                  message: pop,
                  taggedSignature: proof,
                ),
                valid,
              );
              final inner = transparentTransferAuthorizationMessage(
                chainId: chain,
                networkId: name,
                from: from,
                to: to,
                amountBaseUnits: 150000000,
                nonce: 3,
              );
              expect(
                await verifyHybridTaggedSignature(
                  taggedPublicKey: pk,
                  message: taggedDebitMessage(suite, inner),
                  taggedSignature: sig,
                ),
                valid,
              );
            }
          }
        }
      },
    );

    test(
      'a stale ${network.name} client cannot submit after a picker change',
      () async {
        AppNetwork.debugOverride(signingNetworks, saved: network.name);
        final recorder = _PqRecorder();
        final ds = WalletRemoteDataSource(recorder.dio());
        final account = await HybridPqAccount.deriveFromMnemonic(mnemonic);
        addTearDown(account.destroy);
        AppNetwork.debugOverride(signingNetworks, saved: other.networkId);
        await expectLater(
          ds.sendHybridPqTransaction(
            from: account.classicalAddress,
            to: to,
            amountBaseUnits: '1',
            account: account,
          ),
          throwsStateError,
        );
        await expectLater(
          ds.submitTaggedKeyUpgrade(
            address: account.classicalAddress,
            account: account,
            stationOwnerAcknowledged: true,
            allowlistAcknowledged: true,
            nodeBondAcknowledged: true,
          ),
          throwsStateError,
        );
        expect(recorder.requests, isEmpty);
      },
    );
  }

  test('getTaggedKeyStatus and submitTaggedKeyUpgrade build a verifiable ML-DSA-65 upgrade', () async {
    final recorder = _PqRecorder();
    final ds = WalletRemoteDataSource(recorder.dio(), signingDomain: domain);
    final account = await HybridPqAccount.deriveFromMnemonic(mnemonic);

    try {
      final status = await ds.getTaggedKeyStatus(account.classicalAddress);
      expect(status.featureActiveAtNextHeight, isTrue);
      expect(status.upgraded, isFalse);
      expect(status.activeSuite, isNull);

      final res = await ds.submitTaggedKeyUpgrade(
        address: account.classicalAddress,
        account: account,
        stationOwnerAcknowledged: true,
        allowlistAcknowledged: true,
        nodeBondAcknowledged: true,
      );
      expect(res['hash'], 'pq-upgrade-mobile-1');

      final post = recorder.requests.last;
      expect(post.path, '/wallet/tagged-key/upgrade');
      final body = post.data as Map<String, Object>;
      expect(body['account'], account.classicalAddress);
      expect(body['nonce'], 0);

      final newPk = pqHexToBytes(body['new_public_key'] as String);
      final newPopSig = pqHexToBytes(body['new_key_pop_signature'] as String);
      final popMsg = upgradeNewPopMessage(
        chainId: domain.chainId,
        networkId: domain.networkId,
        account: parseAddress20(account.classicalAddress),
        nonce: BigInt.zero,
        newTaggedPublicKey: newPk,
      );
      expect(
        await verifyHybridTaggedSignature(
          taggedPublicKey: newPk,
          message: popMsg,
          taggedSignature: newPopSig,
        ),
        isTrue,
      );

      // Fails closed when feature is inactive.
      recorder.featureActive = false;
      await expectLater(
        ds.submitTaggedKeyUpgrade(
          address: account.classicalAddress,
          account: account,
          stationOwnerAcknowledged: true,
          allowlistAcknowledged: true,
          nodeBondAcknowledged: true,
        ),
        throwsStateError,
      );
    } finally {
      account.destroy();
    }
  });

  test(
    'submitTaggedKeyUpgrade refuses without the station-owner acknowledgement',
    () async {
      final recorder = _PqRecorder();
      final ds = WalletRemoteDataSource(recorder.dio(), signingDomain: domain);
      final account = await HybridPqAccount.deriveFromMnemonic(mnemonic);

      try {
        await expectLater(
          ds.submitTaggedKeyUpgrade(
            address: account.classicalAddress,
            account: account,
            stationOwnerAcknowledged: false,
            allowlistAcknowledged: true,
            nodeBondAcknowledged: true,
          ),
          throwsStateError,
        );
        // Refused before any request: no status read, no upgrade post.
        expect(recorder.requests, isEmpty);
      } finally {
        account.destroy();
      }
    },
  );

  for (final missing in ['allowlist', 'node bond']) {
    test(
      'submitTaggedKeyUpgrade refuses without the $missing acknowledgement',
      () async {
        final recorder = _PqRecorder();
        final ds = WalletRemoteDataSource(
          recorder.dio(),
          signingDomain: domain,
        );
        final account = await HybridPqAccount.deriveFromMnemonic(mnemonic);

        try {
          await expectLater(
            ds.submitTaggedKeyUpgrade(
              address: account.classicalAddress,
              account: account,
              stationOwnerAcknowledged: true,
              allowlistAcknowledged: missing != 'allowlist',
              nodeBondAcknowledged: missing != 'node bond',
            ),
            throwsStateError,
          );
          // Refused before any request: no status read, no upgrade post.
          expect(recorder.requests, isEmpty);
        } finally {
          account.destroy();
        }
      },
    );
  }

  test('allowlist and node-bond notices use plain wording', () {
    final banned = RegExp(
      r'attack|vulnerab|exploit|steal|hijack|weakness|insecure|security|review',
    );
    for (final text in [
      pqUpgradeAllowlistTitle,
      pqUpgradeAllowlistNotice,
      pqUpgradeAllowlistConfirmLabel,
      pqUpgradeNodeBondTitle,
      pqUpgradeNodeBondNotice,
      pqUpgradeNodeBondConfirmLabel,
    ]) {
      expect(banned.hasMatch(text.toLowerCase()), isFalse, reason: text);
    }
    expect(pqUpgradeAllowlistNotice, contains('on-chain send'));
    expect(pqUpgradeNodeBondNotice, contains('withdraw that bond first'));
  });

  test('station-owner notice uses neutral product wording', () {
    final banned = RegExp(
      r'attack|vulnerab|exploit|steal|hijack|weakness|insecure|old key',
    );
    for (final text in [
      pqUpgradeStationNotice,
      pqUpgradeStationOwnerNotice,
      pqUpgradeStationUnknownNotice,
    ]) {
      expect(text, contains('later release'));
      expect(banned.hasMatch(text.toLowerCase()), isFalse);
    }
    expect(pqUpgradeStationOwnerTitle, 'You own a station — please wait');
  });

  test('sendHybridPqTransaction fetches nonce and posts verifiable tagged_key_auth', () async {
    final recorder = _PqRecorder();
    final ds = WalletRemoteDataSource(recorder.dio(), signingDomain: domain);
    final account = await HybridPqAccount.deriveFromMnemonic(mnemonic);

    try {
      final res = await ds.sendHybridPqTransaction(
        from: account.classicalAddress,
        to: to,
        amountBaseUnits: '150000000',
        account: account,
      );
      expect(res['hash'], 'pq-send-mobile-1');
      expect(recorder.requests.map((r) => '${r.method} ${r.path}'), <String>[
        'GET /wallet/${account.classicalAddress}/nonce',
        'POST /wallet/send',
      ]);

      final body = recorder.requests.last.data as Map<String, Object>;
      expect(body.containsKey('auth_pubkey'), isFalse);
      final auth = body[taggedKeyAuthMember] as Map<String, String>;
      final pk = pqHexToBytes(auth['public_key']!);
      final sig = pqHexToBytes(auth['signature']!);
      final inner = transparentTransferAuthorizationMessage(
        chainId: domain.chainId,
        networkId: domain.networkId,
        from: account.classicalAddress,
        to: to,
        amountBaseUnits: 150000000,
        nonce: 3,
      );
      final debit = taggedDebitMessage(
        HybridPqSuite.hybridEd25519MlDsa65,
        inner,
      );
      expect(
        await verifyHybridTaggedSignature(
          taggedPublicKey: pk,
          message: debit,
          taggedSignature: sig,
        ),
        isTrue,
      );
    } finally {
      account.destroy();
    }
  });
}
