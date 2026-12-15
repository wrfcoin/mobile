import 'package:shared_preferences/shared_preferences.dart';

/// The two WRFCoin networks this app can talk to (mainnet launch 2027-01-01).
enum WrfNetwork { testnet, mainnet }

/// Everything that differs between the networks: where the app reads and
/// relays (the API base) and what every signature binds (chain id and network
/// id). Chain ids are opaque strings: the mainnet default is "111".
class NetworkProfile {
  const NetworkProfile({
    required this.network,
    required this.chainId,
    required this.apiBaseUrl,
  });

  final WrfNetwork network;
  final String chainId;
  final String apiBaseUrl;

  /// The network id signed into every preimage: "testnet" or "mainnet".
  String get networkId => network.name;

  /// Short label for chips and rows: "Mainnet" or "Testnet".
  String get label => network == WrfNetwork.mainnet ? 'Mainnet' : 'Testnet';

  bool get isMainnet => network == WrfNetwork.mainnet;
}

/// Chain ids that belong to the test networks (888 today, 777 in old builds).
const Set<String> kTestnetChainIds = {'777', '888'};

/// Why [profile] contradicts itself, or null when it is usable: a mainnet
/// profile carrying a testnet chain id, a testnet profile carrying any other
/// chain id, or no chain id at all. Compared as strings.
String? networkProfileProblem(NetworkProfile profile) {
  final chain = profile.chainId.trim();
  if (chain.isEmpty) return '${profile.label} has no chain id';
  if (chain != profile.chainId) return '${profile.label} chain id has spaces';
  if (profile.isMainnet && chain.startsWith('0')) {
    return 'Mainnet chain ids cannot start with zero';
  }
  final isTestChain = kTestnetChainIds.contains(chain);
  if (profile.isMainnet && isTestChain) {
    return 'chain $chain is a testnet chain, not mainnet';
  }
  if (!profile.isMainnet && !isTestChain) {
    return 'chain $chain is not a testnet chain';
  }
  return null;
}

/// The networks this build knows, from `--dart-define`s:
///
/// | Define | Testnet | Mainnet |
/// |---|---|---|
/// | API base | `API_BASE_URL` | `MAINNET_API_BASE_URL` (unset: no mainnet in this build) |
/// | Chain id | `WRFCOIN_CHAIN_ID` (888) | `MAINNET_CHAIN_ID` (default `111`) |
/// | Default | `DEFAULT_NETWORK=testnet` | `DEFAULT_NETWORK=mainnet` (the 01-01 flip) |
class NetworkCatalog {
  const NetworkCatalog({
    required this.testnet,
    required this.mainnet,
    required this.defaultNetwork,
  });

  final NetworkProfile testnet;

  /// Null when this build has no mainnet endpoint (no switch is offered).
  final NetworkProfile? mainnet;
  final WrfNetwork defaultNetwork;

  NetworkProfile? profile(WrfNetwork network) =>
      network == WrfNetwork.mainnet ? mainnet : testnet;

  /// The networks the user can pick: testnet always, mainnet only when this
  /// build has a usable mainnet profile.
  List<NetworkProfile> get selectable => [
    if (mainnet != null && networkProfileProblem(mainnet!) == null) mainnet!,
    testnet,
  ];

  /// The network to run on: the user's saved choice when this build can serve
  /// it, else the build default when it can, else testnet.
  NetworkProfile resolve(String? saved) {
    WrfNetwork? parse(String? v) => switch (v) {
      'mainnet' => WrfNetwork.mainnet,
      'testnet' => WrfNetwork.testnet,
      _ => null,
    };
    for (final candidate in [parse(saved), defaultNetwork]) {
      if (candidate == null) continue;
      final p = profile(candidate);
      if (p != null && selectable.contains(p)) return p;
    }
    return testnet;
  }
}

/// The network this app process runs on. Read once at startup (and at the
/// start of each background isolate) from the saved choice; a switch saves the
/// new choice and closes the app, so nothing built for one network (clients,
/// caches, signers) ever runs against the other.
class AppNetwork {
  AppNetwork._();

  /// SharedPreferences key holding "testnet" or "mainnet".
  static const String prefsKey = 'wrfcoin.network.v1';

  static const String _testnetChainId = String.fromEnvironment(
    'WRFCOIN_CHAIN_ID',
    defaultValue:
        (bool.fromEnvironment('dart.vm.product') ||
            bool.fromEnvironment('dart.vm.profile'))
        ? ''
        : '888',
  );
  static const String _testnetApi = String.fromEnvironment('API_BASE_URL');
  static const String _mainnetApi = String.fromEnvironment(
    'MAINNET_API_BASE_URL',
  );

  /// The mainnet chain id configured for this build, even without an endpoint.
  static const String mainnetChainId = String.fromEnvironment(
    'MAINNET_CHAIN_ID',
    defaultValue: '111',
  );
  static const String _defaultNetwork = String.fromEnvironment(
    'DEFAULT_NETWORK',
    defaultValue: 'testnet',
  );

  /// This build's networks.
  static const NetworkCatalog buildCatalog = NetworkCatalog(
    testnet: NetworkProfile(
      network: WrfNetwork.testnet,
      chainId: _testnetChainId,
      apiBaseUrl: _testnetApi,
    ),
    mainnet: _mainnetApi == ''
        ? null
        : NetworkProfile(
            network: WrfNetwork.mainnet,
            chainId: mainnetChainId,
            apiBaseUrl: _mainnetApi,
          ),
    defaultNetwork: _defaultNetwork == 'mainnet'
        ? WrfNetwork.mainnet
        : WrfNetwork.testnet,
  );

  static NetworkCatalog _catalog = buildCatalog;
  static NetworkProfile _active = buildCatalog.resolve(null);

  /// The active network. Before [load] runs it is the build default.
  static NetworkProfile get active => _active;

  static NetworkCatalog get catalog => _catalog;

  /// Reads the saved choice. Call before any client or signer is built.
  static Future<NetworkProfile> load({SharedPreferences? prefs}) async {
    final p = prefs ?? await SharedPreferences.getInstance();
    _active = _catalog.resolve(p.getString(prefsKey));
    return _active;
  }

  /// Saves [network] for the next start. The caller then closes the app; the
  /// running process keeps its current network until it exits.
  static Future<void> saveChoice(
    WrfNetwork network, {
    SharedPreferences? prefs,
  }) async {
    final profile = _catalog.profile(network);
    if (profile == null || !_catalog.selectable.contains(profile)) {
      throw StateError('${network.name} is not available in this build');
    }
    final p = prefs ?? await SharedPreferences.getInstance();
    await p.setString(prefsKey, network.name);
  }

  /// A SharedPreferences key for state that only means something on one
  /// network (for example "this station is registered"). Testnet keeps the
  /// historical key so existing installs are unaffected.
  static String scopedKey(String key, [NetworkProfile? profile]) {
    final p = profile ?? _active;
    return p.isMainnet ? mainnetKey(key) : key;
  }

  /// The mainnet copy of [key] (what [scopedKey] uses on mainnet).
  static String mainnetKey(String key) => '$key@mainnet';

  /// Tests only: replace the catalog and active network.
  static void debugOverride(NetworkCatalog catalog, {String? saved}) {
    _catalog = catalog;
    _active = catalog.resolve(saved);
  }

  /// Tests only: back to this build's catalog and default.
  static void debugReset() {
    _catalog = buildCatalog;
    _active = buildCatalog.resolve(null);
  }
}
