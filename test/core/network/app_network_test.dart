import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wrfcoin_mobile/core/constants/api_constants.dart';
import 'package:wrfcoin_mobile/core/network/app_network.dart';
import 'package:wrfcoin_mobile/core/network/network_preferences.dart';
import 'package:wrfcoin_mobile/services/crypto/ed25519_wallet_login.dart';
import 'package:wrfcoin_mobile/services/crypto/signed_transfer.dart';
import 'package:wrfcoin_mobile/services/crypto/transparent_transfer_authorization.dart';

// Mainnet launch (2027-01-01): chain "111", network "mainnet". Test-only URLs.
const _testnet = NetworkProfile(
  network: WrfNetwork.testnet,
  chainId: '888',
  apiBaseUrl: 'https://testnet.example.org/api',
);
const _mainnet = NetworkProfile(
  network: WrfNetwork.mainnet,
  chainId: '111',
  apiBaseUrl: 'https://mainnet.example.org/api',
);
const _both = NetworkCatalog(
  testnet: _testnet,
  mainnet: _mainnet,
  defaultNetwork: WrfNetwork.testnet,
);

const _seed =
    '73457601ecc77e7b2f815efecba192aa0d1f9add743fdfbb9283cb5da3f20883';

void main() {
  tearDown(AppNetwork.debugReset);

  group('which network runs', () {
    test('both public release pins must be distinct canonical values', () {
      final one = '1e' * 32, worker = 'ab' * 32;
      expect(AppNetwork.validReleasePins(one, worker), isTrue);
      for (final invalid in [
        '',
        '00' * 32,
        '0x$one',
        'e' * 63,
        'e' * 65,
        'EE' * 32,
        worker,
      ]) {
        expect(AppNetwork.validReleasePins(invalid, worker), isFalse);
        expect(AppNetwork.validReleasePins(worker, invalid), isFalse);
      }
    });

    test('the default mainnet chain is 111', () {
      expect(AppNetwork.mainnetChainId, '111');
    });

    test('a leading-zero mainnet profile is refused', () {
      const wrong = NetworkCatalog(
        testnet: _testnet,
        mainnet: NetworkProfile(
          network: WrfNetwork.mainnet,
          chainId: '001',
          apiBaseUrl: 'https://mainnet.example.org/api',
        ),
        defaultNetwork: WrfNetwork.mainnet,
      );
      expect(wrong.selectable, [_testnet]);
      expect(wrong.resolve('mainnet'), _testnet);
    });

    test('testnet stays the default until the user (or the 01-01 build) picks mainnet', () {
      expect(_both.resolve(null).network, WrfNetwork.testnet);
      expect(_both.resolve('mainnet').network, WrfNetwork.mainnet);
      expect(_both.resolve('testnet').network, WrfNetwork.testnet);
      expect(_both.resolve('bogus').network, WrfNetwork.testnet);
    });

    test('DEFAULT_NETWORK=mainnet is the one-line flip; a saved testnet choice still wins', () {
      const flipped = NetworkCatalog(
        testnet: _testnet,
        mainnet: _mainnet,
        defaultNetwork: WrfNetwork.mainnet,
      );
      expect(flipped.resolve(null).network, WrfNetwork.mainnet);
      expect(flipped.resolve('testnet').network, WrfNetwork.testnet);
    });

    test('a build without a mainnet endpoint offers testnet only', () {
      const testnetOnly = NetworkCatalog(
        testnet: _testnet,
        mainnet: null,
        defaultNetwork: WrfNetwork.mainnet,
      );
      expect(testnetOnly.selectable, [_testnet]);
      expect(testnetOnly.resolve('mainnet').network, WrfNetwork.testnet);
    });

    test('a mainnet profile carrying a testnet chain id is never offered', () {
      const wrong = NetworkCatalog(
        testnet: _testnet,
        mainnet: NetworkProfile(
          network: WrfNetwork.mainnet,
          chainId: '888',
          apiBaseUrl: 'https://mainnet.example.org/api',
        ),
        defaultNetwork: WrfNetwork.mainnet,
      );
      expect(networkProfileProblem(wrong.mainnet!), contains('testnet chain'));
      expect(wrong.selectable, [_testnet]);
      expect(wrong.resolve('mainnet').network, WrfNetwork.testnet);
    });

    test('mainnet and testnet chain ids cannot be interchanged', () {
      expect(networkProfileProblem(_mainnet), isNull);
      expect(
        networkProfileProblem(
          const NetworkProfile(
            network: WrfNetwork.testnet,
            chainId: '111',
            apiBaseUrl: 'https://testnet.example.org/api',
          ),
        ),
        contains('not a testnet chain'),
      );
      expect(
        networkProfileProblem(
          const NetworkProfile(
            network: WrfNetwork.mainnet,
            chainId: '',
            apiBaseUrl: 'https://mainnet.example.org/api',
          ),
        ),
        contains('no chain id'),
      );
    });
  });

  group('the saved choice', () {
    test(
      'load reads it; saveChoice writes it; an unavailable network is refused',
      () async {
        SharedPreferences.setMockInitialValues({
          NetworkPreferences.prefsKey: 'mainnet',
        });
        final prefs = await SharedPreferences.getInstance();
        AppNetwork.debugOverride(_both);
        expect(
          (await NetworkPreferences.load(prefs: prefs)).network,
          WrfNetwork.mainnet,
        );

        await NetworkPreferences.saveChoice(WrfNetwork.testnet, prefs: prefs);
        expect(prefs.getString(NetworkPreferences.prefsKey), 'testnet');

        AppNetwork.debugOverride(
          const NetworkCatalog(
            testnet: _testnet,
            mainnet: null,
            defaultNetwork: WrfNetwork.testnet,
          ),
        );
        await expectLater(
          NetworkPreferences.saveChoice(WrfNetwork.mainnet, prefs: prefs),
          throwsStateError,
        );
      },
    );

    test(
      'network-only state gets a mainnet key; testnet keeps the old key',
      () {
        AppNetwork.debugOverride(_both, saved: 'mainnet');
        expect(
          AppNetwork.scopedKey('mobile_station_registered_v2'),
          'mobile_station_registered_v2@mainnet',
        );
        AppNetwork.debugOverride(_both, saved: 'testnet');
        expect(
          AppNetwork.scopedKey('mobile_station_registered_v2'),
          'mobile_station_registered_v2',
        );
      },
    );
  });

  group('everything follows the active network', () {
    test('signing domain and API base on mainnet', () {
      AppNetwork.debugOverride(_both, saved: 'mainnet');
      expect(
        TransferSigningDomain.configured,
        const TransferSigningDomain(chainId: '111', networkId: 'mainnet'),
      );
      expect(ApiConstants.effectiveBaseUrl, 'https://mainnet.example.org/api');
      expect(Ed25519LoginExpectation.configured().chainId, '111');
      expect(Ed25519LoginExpectation.configured().network, 'mainnet');
      expect(
        Ed25519LoginExpectation.configured().origin,
        'https://mainnet.example.org',
      );
    });

    test('signing domain and API base on testnet', () {
      AppNetwork.debugOverride(_both, saved: 'testnet');
      expect(
        TransferSigningDomain.configured,
        const TransferSigningDomain(chainId: '888', networkId: 'testnet'),
      );
      expect(ApiConstants.effectiveBaseUrl, 'https://testnet.example.org/api');
    });

    test('a transfer signed on mainnet does not verify on testnet (or for chain "1")', () async {
      AppNetwork.debugOverride(_both, saved: 'mainnet');
      final signer = await Ed25519TransferSigner.fromSeedHex(_seed);
      const from = '0x1111111111111111111111111111111111111111';
      const to = '0x2222222222222222222222222222222222222222';
      final body = await buildSignedTransferBody(
        signer: signer,
        domain: TransferSigningDomain.configured,
        from: from,
        to: to,
        amountBaseUnits: '1000',
        nonce: '5',
      );
      final signature = Signature(
        _bytes(body['auth_signature']!),
        publicKey: SimplePublicKey(
          _bytes(body['auth_pubkey']!),
          type: KeyPairType.ed25519,
        ),
      );
      Future<bool> verifies(String chainId, String networkId) =>
          Ed25519().verify(
            transparentTransferAuthorizationMessage(
              chainId: chainId,
              networkId: networkId,
              from: from,
              to: to,
              amountBaseUnits: 1000,
              nonce: 5,
            ),
            signature: signature,
          );
      expect(await verifies('111', 'mainnet'), isTrue);
      expect(await verifies('888', 'testnet'), isFalse);
      expect(await verifies('1', 'mainnet'), isFalse);
      expect(await verifies('111', 'testnet'), isFalse);
    });
  });

  group('login challenge names the network', () {
    String challenge(String purpose, String chain, String network) => [
      ed25519WalletLoginDomain,
      'mainnet.example.org wants you to sign in with your WRFCoin ed25519 account:',
      '0x1212121212121212121212121212121212121212',
      '',
      purpose,
      '',
      'URI: https://mainnet.example.org',
      'Version: 1',
      'Scheme: ed25519',
      'Chain ID: $chain',
      'Network: $network',
      'Nonce: ${'ab' * 32}',
      'Issued At: 2027-01-01T18:00:00.000Z',
      'Expiration Time: 2027-01-01T18:05:00.000Z',
    ].join('\n');
    const expected = Ed25519LoginExpectation(
      origin: 'https://mainnet.example.org',
      chainId: '111',
      network: 'mainnet',
    );
    String? problem(String message) => ed25519LoginChallengeProblem(
      message: message,
      address: '0x1212121212121212121212121212121212121212',
      nonce: 'ab' * 32,
      expected: expected,
      now: DateTime.utc(2027, 1, 1, 18, 1),
    );

    test('accepts the mainnet challenge for chain 111', () {
      expect(
        problem(challenge('Sign in to WRFCoin Mainnet.', '111', 'mainnet')),
        isNull,
      );
    });

    test(
      'refuses the testnet line, chain "1" and the testnet network on mainnet',
      () {
        expect(
          problem(challenge('Sign in to WRFCoin Testnet.', '111', 'mainnet')),
          isNotNull,
        );
        expect(
          problem(challenge('Sign in to WRFCoin Mainnet.', '1', 'mainnet')),
          isNotNull,
        );
        expect(
          problem(challenge('Sign in to WRFCoin Mainnet.', '111', 'testnet')),
          isNotNull,
        );
      },
    );

    test('testnet purpose line unchanged', () {
      expect(walletLoginPurpose('testnet'), 'Sign in to WRFCoin Testnet.');
    });
  });
}

List<int> _bytes(String hex) => [
  for (var i = 0; i < hex.length; i += 2)
    int.parse(hex.substring(i, i + 2), radix: 16),
];
