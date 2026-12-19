# Required signing chain for release and profile builds

Set `--dart-define=WRFCOIN_CHAIN_ID=<confirmed-chain-id>` on every release or profile
build, including direct Flutter builds. Unset or empty values fail constant
evaluation; there is no release or profile fallback. Fastlane requires `WRFCOIN_CHAIN_ID`
to be the exact Testnet ID `777` or `888`, even with a Mainnet default. The network define
still defaults to `testnet`. Confirm both values against the selected deployment.
Debug builds retain their development default.

## Fastlane network selection

The app always includes Testnet. Set the repository variable
`WRFCOIN_CHAIN_ID` to the test chain ID (`888` for public Testnet).
The separate mainnet profile uses the app's `111` default.

| Intended release | DEFAULT_NETWORK | MAINNET_API_BASE_URL | REQUIRE_MAINNET |
|---|---|---|---|
| Testnet only | testnet | unset | false |
| Both, new users on Testnet | testnet | mainnet HTTPS API ending in /api | true |
| Both, new users on Mainnet | mainnet | mainnet HTTPS API ending in /api | true |

Set these repository variables before dispatch. For local Fastlane runs use the
same environment names. The default remains testnet when unset. REQUIRE_MAINNET
defaults to false. Set it to true for a dual-network build so a missing URL
stops preflight even when Testnet is the default. The same validation and
settings apply to IPA and app bundle builds. The choice saved by a user takes
precedence over the build default.

Run `ruby scripts/test-release-network.rb` for the offline argument checks.
These stub the existing DNS and pin validation commands and do not build an app.

## Offline build checks

Run `bash scripts/test-release-chain-define.sh` to compile the real signing
domain: unset and empty release/profile values must fail; explicit test chain values
must survive compilation; the debug default must remain unchanged. The CI
analyze-test job runs these controls. No keystore or node is needed.

The profile helper also requires `WRFCOIN_CHAIN_ID` and passes it unchanged.
For example, set `WRFCOIN_CHAIN_ID=<confirmed-chain-id>` before running
`scripts/build_profile_apk.sh <https-api-url>`. Its stub-only control is
`bash scripts/test_build_profile_apk_gate.sh`; no APK or network access is needed.

## Which network an install starts on

`--dart-define=DEFAULT_NETWORK=mainnet` starts new installs on mainnet. It needs
`--dart-define=MAINNET_API_BASE_URL=<https-api-url>`: without it the build does not
compile (the same script checks this). Left out, new installs start on testnet.

The default is for new installs only. An install that was used before stays on testnet
until its user picks a network in Settings, and is told once that mainnet is available.
See `NetworkPreferences.load`.

## Mainnet block and worker identity

For any build with MAINNET_API_BASE_URL, provide the public variables
MAINNET_GENESIS_HASH and WRFCOIN_PRESSURE_WORKER_PUBKEY as distinct nonzero
64-character lowercase hexadecimal strings. Use the actual block-one hash
agreed by independent readers on the intended network and the reviewed
weather worker verification key. These values are public. Never use a private
key, recovery words, token, input digest or a rehearsal pin for another run.

Fastlane supplies them as Dart defines. Both local and workflow releases need
these settings, even if Testnet is selected by default. Direct builds must
supply the two defines too. A build that only offers Testnet needs neither.
A syntactically valid pin still requires an independent comparison at release.
When the actual first block is not yet known, keep the Mainnet client on hold.
