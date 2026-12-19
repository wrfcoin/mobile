import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wrfcoin_mobile/core/errors/failures.dart';
import 'package:wrfcoin_mobile/core/network/app_network.dart';
import 'package:wrfcoin_mobile/features/wallet/data/datasources/wallet_remote_datasource.dart';
import 'package:wrfcoin_mobile/features/wallet/data/repositories/wallet_repository_impl.dart';
import 'package:wrfcoin_mobile/services/crypto/pq_hybrid.dart';
import 'package:wrfcoin_mobile/services/crypto/signed_transfer.dart';
import 'package:wrfcoin_mobile/services/crypto/transparent_transfer_authorization.dart';

import '../../../test_helpers/signing_networks.dart';

class _RepoPqDio {
  final List<RequestOptions> requests = <RequestOptions>[];
  bool upgraded = false;
  int? forceSendStatus;

  Dio dio() {
    final d = Dio();
    d.interceptors.add(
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
                    'next_height': 62205,
                    'feature_active_at_next_height': true,
                    'next_nonce': 0,
                    'generation': upgraded ? 1 : 0,
                    'upgraded': upgraded,
                    'suite_tag': upgraded ? 16 : null,
                    'suite_name': upgraded ? 'HybridEd25519MlDsa65' : null,
                    'key_id': upgraded ? 'ab' * 32 : null,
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
                  'nonce': '4',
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
                data: <String, dynamic>{
                  'hash': List.filled(64, 'a').join(),
                  'status': 'submitted',
                  'settled': false,
                },
              ),
            );
            return;
          }
          if (options.method == 'POST' && options.path == '/wallet/send') {
            if (forceSendStatus != null) {
              handler.reject(
                DioException(
                  requestOptions: options,
                  response: Response(
                    requestOptions: options,
                    statusCode: forceSendStatus,
                    data: const <String, dynamic>{'error': 'conflict'},
                  ),
                  type: DioExceptionType.badResponse,
                ),
              );
              return;
            }
            handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 202,
                data: <String, dynamic>{
                  'hash': List.filled(64, 'e').join(),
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
    return d;
  }
}

void main() {
  const mnemonic =
      'abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about';
  const to = '0x2222222222222222222222222222222222222222';
  const domain = TransferSigningDomain(chainId: '111', networkId: 'mainnet');

  test('WalletRepositoryImpl relays tagged-key status, upgrade, and verifiable hybrid PQ transfers', () async {
    AppNetwork.debugOverride(signingNetworks, saved: 'mainnet');
    addTearDown(AppNetwork.debugReset);
    final server = _RepoPqDio();
    final remote = WalletRemoteDataSource(
      server.dio(),
      mainnetGenesisHash: 'ba' * 32,
    );
    final repo = WalletRepositoryImpl(remote);
    final account = await HybridPqAccount.deriveFromMnemonic(mnemonic);
    try {
      final statusRes = await repo.getTaggedKeyStatus(account.classicalAddress);
      expect(statusRes.isRight(), isTrue);
      final status = statusRes.getOrElse((_) => throw StateError('no'));
      expect(status.featureActiveAtNextHeight, isTrue);
      expect(status.upgraded, isFalse);

      // Missing acknowledgement maps StateError -> ServerFailure cleanly.
      final blocked = await repo.submitTaggedKeyUpgrade(
        address: account.classicalAddress,
        account: account,
        stationOwnerAcknowledged: false,
        allowlistAcknowledged: true,
        nodeBondAcknowledged: true,
      );
      expect(blocked.isLeft(), isTrue);

      // Full upgrade succeeds.
      final upgrade = await repo.submitTaggedKeyUpgrade(
        address: account.classicalAddress,
        account: account,
        stationOwnerAcknowledged: true,
        allowlistAcknowledged: true,
        nodeBondAcknowledged: true,
      );
      expect(upgrade.isRight(), isTrue);

      // Hybrid PQ send submits verifiable tagged_key_auth over domain 111/mainnet.
      String? recordedNonce;
      final reviewed = await remote.getTransferFee(account.classicalAddress);
      final sendRes = await repo.sendHybridPqTransaction(
        reviewedFee: reviewed,
        from: account.classicalAddress,
        to: to,
        amountBaseUnits: '250000000',
        account: account,
        onBeforeSubmit: (n) async => recordedNonce = n,
      );
      expect(sendRes.isRight(), isTrue);
      expect(recordedNonce, '4');

      final post = server.requests.last;
      expect(post.path, '/wallet/send');
      final body = post.data as Map<String, Object>;
      expect(body.containsKey('auth_pubkey'), isFalse);
      expect(body.containsKey('auth_signature'), isFalse);
      final auth = body['tagged_key_auth'] as Map<String, String>;
      final inner = transparentTransferAuthorizationMessage(
        chainId: domain.chainId,
        networkId: domain.networkId,
        from: account.classicalAddress,
        to: to,
        amountBaseUnits: 250000000,
        nonce: 4,
      );
      final debitMsg = taggedDebitMessage(account.suite, inner);
      expect(
        await verifyHybridTaggedSignature(
          taggedPublicKey: pqHexToBytes(auth['public_key']!),
          message: debitMsg,
          taggedSignature: pqHexToBytes(auth['signature']!),
        ),
        isTrue,
      );

      // 409 maps to pendingTransferMessage just like classical sendTransaction.
      server.forceSendStatus = 409;
      final conflict = await repo.sendHybridPqTransaction(
        reviewedFee: reviewed,
        from: account.classicalAddress,
        to: to,
        amountBaseUnits: '100000000',
        account: account,
      );
      expect(conflict.fold((f) => (f.statusCode, f.message), (_) => null), (
        409,
        pendingTransferMessage,
      ));

      // Invalid address maps ArgumentError -> ValidationFailure.
      final badAddr = await repo.getTaggedKeyStatus('not-an-address');
      expect(badAddr.fold((f) => f, (_) => null), isA<ValidationFailure>());
    } finally {
      account.destroy();
    }
    // Destroyed signer refuses further signing.
    await expectLater(
      account.signClassicalEd25519(Uint8List.fromList([1, 2, 3])),
      throwsStateError,
    );
  });
}
