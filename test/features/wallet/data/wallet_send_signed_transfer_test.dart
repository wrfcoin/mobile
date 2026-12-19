import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wrfcoin_mobile/core/network/app_network.dart';
import 'package:wrfcoin_mobile/core/utils/wrf_units.dart';
import 'package:wrfcoin_mobile/features/wallet/data/datasources/wallet_remote_datasource.dart';
import 'package:wrfcoin_mobile/features/wallet/data/models/transfer_fee.dart';
import 'package:wrfcoin_mobile/services/crypto/signed_transfer.dart';
import 'package:wrfcoin_mobile/services/crypto/transparent_transfer_authorization.dart';
import 'package:wrfcoin_mobile/services/crypto/wallet_setup_service.dart';

/// core4 golden `transparent_transfer_authorization_v2` signer secret
/// (signing_preimage_v2.json case 10). Public test data.
const _vectorSecretHex =
    '73457601ecc77e7b2f815efecba192aa0d1f9add743fdfbb9283cb5da3f20883';

List<int> _unhex(String hex) => <int>[
  for (var i = 0; i < hex.length; i += 2)
    int.parse(hex.substring(i, i + 2), radix: 16),
];

class _Recorder {
  final List<RequestOptions> requests = <RequestOptions>[];
  Object nonceResponse = const <String, dynamic>{'nonce': '5'};
  Object? afterSigning;
  int nonceStatus = 200;

  Dio dio() {
    final dio = Dio();
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          requests.add(options);
          if (options.method == 'GET') {
            if (nonceStatus != 200) {
              handler.reject(
                DioException(
                  requestOptions: options,
                  type: DioExceptionType.badResponse,
                  response: Response(
                    requestOptions: options,
                    statusCode: nonceStatus,
                    data: const <String, dynamic>{'error': true},
                  ),
                ),
              );
              return;
            }
            handler.resolve(
              Response(
                requestOptions: options,
                data: requests.length == 3
                    ? afterSigning ?? nonceResponse
                    : nonceResponse,
              ),
            );
            return;
          }
          handler.resolve(
            Response(
              requestOptions: options,
              statusCode: 202,
              data: const <String, dynamic>{
                'hash': '0xtx',
                'status': 'submitted',
                'settled': false,
              },
            ),
          );
        },
      ),
    );
    return dio;
  }
}

void main() {
  late Ed25519TransferSigner signer;
  late String from;
  const to = '0x2222222222222222222222222222222222222222';

  setUp(() async {
    signer = await Ed25519TransferSigner.fromSeedHex(_vectorSecretHex);
    from = WalletSetupService().chainAddressFromEd25519(signer.publicKey);
  });

  test(
    'fetches the account nonce then posts the exact signed base-unit body',
    () async {
      final recorder = _Recorder();
      final dataSource = WalletRemoteDataSource(recorder.dio());
      final amountBaseUnits = wrfDisplayToBaseUnits('1.5')!;

      final result = await dataSource.sendTransaction(
        from: from,
        to: to,
        amountBaseUnits: amountBaseUnits,
        signer: signer,
      );

      expect(result['status'], 'submitted');
      expect(recorder.requests.map((r) => '${r.method} ${r.path}'), [
        'GET /wallet/$from/nonce',
        'POST /wallet/send',
      ]);

      final body = Map<String, dynamic>.from(
        recorder.requests.last.data as Map,
      );
      // Exactly the fields backend parseSignedTransfer reads; no memo, no
      // display amount, no floating point.
      expect(body.keys.toSet(), {
        'from',
        'to',
        'amount',
        'nonce',
        'auth_pubkey',
        'auth_signature',
      });
      expect(body['from'], from);
      expect(body['to'], to);
      expect(body['amount'], '150000000');
      expect(body['nonce'], '5');

      final vector = jsonDecode(
        File('contract-fixtures/transparent-transfer-auth-vector.json')
            .readAsStringSync(),
      ) as Map<String, dynamic>;
      expect(
        body['auth_pubkey'],
        (vector['case'] as Map)['signer_public_key_hex'],
      );

      // The signature verifies over the canonical preimage for exactly the
      // posted strings, at the configured 888/testnet domain.
      final message = transparentTransferAuthorizationMessage(
        chainId: '888',
        networkId: 'testnet',
        from: from,
        to: to,
        amountBaseUnits: 150000000,
        nonce: 5,
      );
      final valid = await Ed25519().verify(
        message,
        signature: Signature(
          _unhex(body['auth_signature'] as String),
          publicKey: SimplePublicKey(
            signer.publicKey,
            type: KeyPairType.ed25519,
          ),
        ),
      );
      expect(valid, isTrue);
    },
  );

  test('signs and posts the same lowercased recipient string', () async {
    final recorder = _Recorder();
    final dataSource = WalletRemoteDataSource(recorder.dio());
    const mixedCase = '0xABCDEFabcdef0000000000000000000000000001';

    await dataSource.sendTransaction(
      from: from.toUpperCase().replaceFirst('0X', '0x'),
      to: mixedCase,
      amountBaseUnits: '1',
      signer: signer,
    );

    final body = Map<String, dynamic>.from(recorder.requests.last.data as Map);
    expect(body['from'], from);
    expect(body['to'], mixedCase.toLowerCase());
    final expected = await buildSignedTransferBody(
      signer: signer,
      domain: TransferSigningDomain.configured,
      from: from,
      to: mixedCase.toLowerCase(),
      amountBaseUnits: '1',
      nonce: '5',
    );
    expect(body, expected);
  });

  group('backend and edge contract', () {
    test('the POST body is exactly SIGNED_TRANSFER_CONTRACT.fields', () async {
      final recorder = _Recorder();
      await WalletRemoteDataSource(recorder.dio()).sendTransaction(
        from: from,
        to: to,
        amountBaseUnits: '200000000',
        signer: signer,
      );
      final post = recorder.requests.singleWhere((r) => r.method == 'POST');
      expect(post.path, '/wallet/send');
      expect(post.uri.query, isEmpty, reason: 'the edge admits no query');
      final body = post.data as Map<String, String>;
      // backend wallet-transfer-contract.js SIGNED_TRANSFER_CONTRACT.fields.
      // No fee: the signature covers from|to|amount|nonce, and the node
      // declares the fee itself.
      expect(body.keys.toSet(), {
        'from',
        'to',
        'amount',
        'nonce',
        'auth_pubkey',
        'auth_signature',
      });
      // The same rules as backend parseSignedTransfer.
      final launchAddress = RegExp(r'^0x[0-9a-f]{40}$');
      expect(body['from'], matches(launchAddress));
      expect(body['to'], matches(launchAddress));
      expect(body['amount'], matches(RegExp(r'^[1-9]\d*$')));
      expect(BigInt.parse(body['amount']!) <= maxJsonSafeBaseUnits, isTrue);
      expect(body['nonce'], matches(RegExp(r'^\d{1,20}$')));
      expect(body['auth_pubkey'], matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(body['auth_signature'], matches(RegExp(r'^[0-9a-f]{128}$')));
    });

    test('sending calls only the nonce read and the send route', () async {
      final recorder = _Recorder();
      await WalletRemoteDataSource(recorder.dio()).sendTransaction(
        from: from,
        to: to,
        amountBaseUnits: '1',
        signer: signer,
      );
      expect(recorder.requests.map((r) => '${r.method} ${r.path}'), [
        'GET /wallet/$from/nonce',
        'POST /wallet/send',
      ]);
    });

    test('the fee read uses the admitted nonce path and no query', () async {
      final recorder = _Recorder();
      final quote = await WalletRemoteDataSource(recorder.dio())
          .getTransferFee('0xABCDEF0000000000000000000000000000000001');
      final read = recorder.requests.single;
      expect(read.method, 'GET');
      // The edge rule is ^/api/wallet/0x[0-9a-f]{40}/nonce$ with no query.
      expect(
        read.path,
        '/wallet/0xabcdef0000000000000000000000000000000001/nonce',
      );
      expect(read.uri.query, isEmpty);
      expect(quote.state, TransferFeeState.notReported);
    });

    test('a failed fee read is an error, never a quiet zero', () async {
      final recorder = _Recorder()..nonceStatus = 503;
      await expectLater(
        WalletRemoteDataSource(recorder.dio()).getTransferFee(from),
        throwsA(isA<DioException>()),
      );
    });
  });

  group('Mainnet review binding', () {
    const testnet = NetworkProfile(
      network: WrfNetwork.testnet,
      chainId: '888',
      apiBaseUrl: 'https://test.example.org/api',
    );
    const main = NetworkProfile(
      network: WrfNetwork.mainnet,
      chainId: '111',
      apiBaseUrl: 'https://main.example.org/api',
    );
    setUp(() {
      AppNetwork.debugOverride(
        const NetworkCatalog(
          testnet: testnet,
          mainnet: main,
          defaultNetwork: WrfNetwork.mainnet,
        ),
      );
    });
    tearDown(AppNetwork.debugReset);

    test('uses both unmodified compiled quotes with spendable separate from earnings', () async {
      final records = jsonDecode(
        File('test/fixtures/native-transfer-review.json').readAsStringSync(),
      ) as List;
      expect(records.length, 2);
      for (final item in records) {
        final view = item['nonceView'] as Map<String, dynamic>;
        final who = view['address'] as String;
        final rec = _Recorder()..nonceResponse = view;
        final source = WalletRemoteDataSource(
          rec.dio(),
          mainnetGenesisHash: '1e' * 32,
        );
        final quote = await source.getTransferFee(
          '0x${who.substring(2).toUpperCase()}',
        );
        expect(quote.spendable, BigInt.from(800000000));
        expect(quote.spendable.toString(), item['accountView']['balance']);
        expect(
          quote.spendable.toString(),
          isNot(item['accountView']['earned_balance_total']),
        );
        expect(quote.nonce, '5');
        expect(quote.nextHeight, 7101);
        expect(quote.baseUnits.toString(), view['transfer_fee']['base_units']);
        // This field describes an inactive fee scheduled for the future.
        // A currently active fee is represented by the explicit base units.
        expect(quote.scheduled, isFalse);
        (view['transfer_fee'] as Map).remove('sponsorable');
        expect(
          (await source.getTransferFee(who)).state,
          TransferFeeState.unknown,
        );
      }
    });
    final pin = 'ba' * 32;
    Map<String, dynamic> quote({bool fees = true}) => {
      'chain': {'chainId': '111', 'networkId': 'mainnet', 'genesisHash': pin},
      'address': from,
      'nonce': '5',
      'spendable_base_units': '6000',
      'transfer_fee': {
        'feature': 'transfer_fee_burn',
        'active': fees,
        'scheduled': fees,
        'sponsorable': fees,
        'burned': true,
        'base_units': fees ? '5000' : '0',
        'next_height': 3,
      },
    };

    test(
      'a failed outer envelope never confirms a fee or an account nonce',
      () async {
        final rec = _Recorder()..nonceResponse = {'ok': false, 'data': quote()};
        final source = WalletRemoteDataSource(
          rec.dio(),
          mainnetGenesisHash: pin,
        );
        await expectLater(source.getTransferFee(from), throwsStateError);
        await expectLater(source.getAccountNonce(from), throwsStateError);
      },
    );

    test('an unbound nonce cannot resolve Mainnet send status', () async {
      final rec = _Recorder()..nonceResponse = quote();
      final source = WalletRemoteDataSource(rec.dio(), mainnetGenesisHash: pin);
      expect(await source.getAccountNonce(from), '5');
      rec.nonceResponse = {...quote(), 'address': to};
      await expectLater(source.getAccountNonce(from), throwsStateError);
    });

    test(
      'an inconsistent response after signing does not submit or mark pending',
      () async {
        final rec = _Recorder()
          ..nonceResponse = quote()
          ..afterSigning = quote(fees: false);
        final source = WalletRemoteDataSource(
          rec.dio(),
          mainnetGenesisHash: pin,
        );
        final agreed = await source.getTransferFee(from);
        var began = false;
        await expectLater(
          source.sendTransaction(
            from: from,
            to: to,
            amountBaseUnits: '10',
            signer: signer,
            reviewedFee: agreed,
            onBeforeSubmit: (_) async {
              began = true;
            },
          ),
          throwsStateError,
        );
        expect(began, isFalse);
        expect(rec.requests.map((r) => r.method), ['GET', 'GET', 'GET']);
      },
    );

    for (final fees in [false, true]) {
      test(
        'a bound quote in either approved scenario can be signed, fees=$fees',
        () async {
          final rec = _Recorder()..nonceResponse = quote(fees: fees);
          final source = WalletRemoteDataSource(
            rec.dio(),
            mainnetGenesisHash: '0x$pin',
          );
          final reviewed = await source.getTransferFee(from);
          expect(reviewed.reserveBaseUnits, BigInt.from(fees ? 5000 : 0));
          expect(reviewed.spendable, BigInt.from(6000));
          await source.sendTransaction(
            from: from,
            to: to,
            amountBaseUnits: '1000',
            signer: signer,
            reviewedFee: reviewed,
          );
          expect(rec.requests.map((r) => r.method), [
            'GET',
            'GET',
            'GET',
            'POST',
          ]);
          final body = rec.requests.last.data as Map;
          expect(body['nonce'].toString(), '5');
          for (final field in [
            'transfer_fee',
            'fee',
            'chain',
            'spendable_base_units',
            'blockOne',
          ]) {
            expect(body.containsKey(field), isFalse);
          }
        },
      );
    }

    test(
      'rejects changes after confirmation without leaving a pending post',
      () async {
        final rec = _Recorder()..nonceResponse = quote();
        final source = WalletRemoteDataSource(
          rec.dio(),
          mainnetGenesisHash: pin,
        );
        final reviewed = await source.getTransferFee(from);
        final base = quote();
        final chain = base['chain'] as Map;
        final fee = base['transfer_fee'] as Map;
        for (final bad in [
          {
            'chain': {...chain, 'chainId': 111},
          },
          {
            'chain': {...chain, 'chainId': '888'},
          },
          {
            'chain': {...chain, 'networkId': 'testnet'},
          },
          {
            'chain': {...chain, 'genesisHash': 'aa' * 32},
          },
          {'transfer_fee': null},
          {
            'transfer_fee': {...fee, 'scheduled': false},
          },
          {
            'transfer_fee': {...fee, 'sponsorable': false},
          },
          {
            'transfer_fee': {...fee, 'next_height': 2},
          },
          {
            'transfer_fee': {...fee, 'base_units': '1'},
          },
          {
            'transfer_fee': {...fee, 'burned': false},
          },
          {'address': to},
          {'nonce': '6'},
          {'nonce': 5},
          {'spendable_base_units': '7777'},
          {'spendable_base_units': '5999'},
          {'spendable_base_units': 6000},
          quote(fees: false),
        ]) {
          rec.nonceResponse = {...base, ...bad};
          var pending = false;
          await expectLater(
            source.sendTransaction(
              from: from,
              to: to,
              amountBaseUnits: '1000',
              signer: signer,
              reviewedFee: reviewed,
              onBeforeSubmit: (_) async {
                pending = true;
              },
            ),
            throwsStateError,
          );
          expect(pending, isFalse);
        }
        expect(rec.requests.where((r) => r.method == 'POST'), isEmpty);
      },
    );

    test('a quote never crosses into Testnet or another account', () async {
      final rec = _Recorder()..nonceResponse = quote();
      final source = WalletRemoteDataSource(rec.dio(), mainnetGenesisHash: pin);
      final reviewed = await source.getTransferFee(from);
      expect((await source.getTransferFee(to)).state, TransferFeeState.unknown);
      AppNetwork.debugReset();
      await expectLater(
        source.sendTransaction(
          from: from,
          to: to,
          amountBaseUnits: '10',
          signer: signer,
          reviewedFee: reviewed,
        ),
        throwsStateError,
      );
      expect(rec.requests.where((r) => r.method == 'POST'), isEmpty);
    });

    test('Mainnet accepts only the assigned chain id', () {
      for (final id in ['112', '1', '111.0', 'wrfcoin-main']) {
        expect(
          networkProfileProblem(
            NetworkProfile(
              network: WrfNetwork.mainnet,
              chainId: id,
              apiBaseUrl: main.apiBaseUrl,
            ),
          ),
          isNotNull,
        );
      }
    });

    test(
      'a nonce without a stated and verified release fee has no zero reserve',
      () async {
        final recorder = _Recorder();
        final result = await WalletRemoteDataSource(recorder.dio())
            .getTransferFee(from);
        expect(result.state, TransferFeeState.unknown);
        expect(result.reserveBaseUnits, isNull);
      },
    );

    test('missing Mainnet review cannot be posted', () async {
      final recorder = _Recorder();
      final source = WalletRemoteDataSource(recorder.dio());
      await expectLater(
        source.sendTransaction(
          from: from,
          to: to,
          amountBaseUnits: '1',
          signer: signer,
        ),
        throwsStateError,
      );
      expect(recorder.requests.where((r) => r.method == 'POST'), isEmpty);
    });
  });

  test('refuses to sign for an address the key does not control', () async {
    final recorder = _Recorder();
    final dataSource = WalletRemoteDataSource(recorder.dio());

    await expectLater(
      dataSource.sendTransaction(
        from: '0x1111111111111111111111111111111111111111',
        to: to,
        amountBaseUnits: '1',
        signer: signer,
      ),
      throwsStateError,
    );
    expect(recorder.requests, isEmpty);
  });

  test('a rejected nonce read (JWT sub != address) never posts', () async {
    final recorder = _Recorder()..nonceStatus = 403;
    final dataSource = WalletRemoteDataSource(recorder.dio());

    await expectLater(
      dataSource.sendTransaction(
        from: from,
        to: to,
        amountBaseUnits: '1',
        signer: signer,
      ),
      throwsA(isA<DioException>()),
    );
    expect(recorder.requests.map((r) => r.method), ['GET']);
  });

  test('a missing or non-integer nonce never posts', () async {
    for (final payload in [
      const <String, dynamic>{},
      const <String, dynamic>{'nonce': '1.5'},
      const <String, dynamic>{'nonce': -1},
    ]) {
      final recorder = _Recorder()..nonceResponse = payload;
      final dataSource = WalletRemoteDataSource(recorder.dio());
      await expectLater(
        dataSource.sendTransaction(
          from: from,
          to: to,
          amountBaseUnits: '1',
          signer: signer,
        ),
        throwsStateError,
        reason: '$payload',
      );
      expect(recorder.requests.map((r) => r.method), ['GET']);
    }
  });

  group('following a send', () {
    test(
      'the record is written with the signed nonce before the post',
      () async {
        final recorder = _Recorder();
        final seen = <String>[];
        await WalletRemoteDataSource(recorder.dio()).sendTransaction(
          from: from,
          to: to,
          amountBaseUnits: '100',
          signer: signer,
          onBeforeSubmit: (nonce) async {
            seen.add(nonce);
            expect(recorder.requests.where((r) => r.method == 'POST'), isEmpty);
          },
        );
        expect(seen, ['5']);
        expect(
          recorder.requests.where((r) => r.method == 'POST'),
          hasLength(1),
        );
      },
    );

    test('no nonce read means no record and no post', () async {
      final recorder = _Recorder()..nonceStatus = 503;
      var called = false;
      await expectLater(
        WalletRemoteDataSource(recorder.dio()).sendTransaction(
          from: from,
          to: to,
          amountBaseUnits: '100',
          signer: signer,
          onBeforeSubmit: (_) async => called = true,
        ),
        throwsA(isA<DioException>()),
      );
      expect(called, isFalse);
    });

    test(
      'history is read with the exact query the public edge admits',
      () async {
        final recorder = _Recorder()
          ..nonceResponse = const <String, dynamic>{
            'items': <Map<String, dynamic>>[],
          };
        await WalletRemoteDataSource(
          recorder.dio(),
        ).findIncludedBlock('0xABCDEF0000000000000000000000000000000001', 'aa');
        final request = recorder.requests.single;
        expect(
          request.uri.toString(),
          '/wallet/0xabcdef0000000000000000000000000000000001/transactions'
          '?limit=50&offset=0',
        );
        expect(request.queryParameters, isEmpty);
      },
    );

    test('a send is found in history by its id, 0x or not, any case', () async {
      final id = List.filled(64, 'a').join();
      Future<int?> find(String hash, Object? rowId, Object? height) {
        final recorder = _Recorder()
          ..nonceResponse = <String, dynamic>{
            'items': [
              {'txId': List.filled(64, 'b').join(), 'blockHeight': 1},
              {'txId': rowId, 'blockHeight': height},
            ],
          };
        return WalletRemoteDataSource(recorder.dio())
            .findIncludedBlock(from, hash);
      }

      expect(await find(id, id, 42), 42);
      expect(await find('0x$id', id.toUpperCase(), 42), 42);
      expect(await find(id, '0x$id', 42), 42);
      expect(await find(id, List.filled(64, 'c').join(), 42), isNull);
      expect(
        await find(id, id, null),
        isNull,
        reason: 'a row with no block is not an inclusion',
      );
    });
  });
}
