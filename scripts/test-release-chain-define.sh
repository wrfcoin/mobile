#!/usr/bin/env bash
# Compile the real, dependency-free signing domain; no Android SDK or keys.
set -euo pipefail
cd "$(dirname "$0")/.."
task_dir=$(mktemp -d)
trap 'result=$?; if [[ $result != 0 ]]; then cat "$task_dir/build.log"; fi; rm -f "$task_dir/probe.dart" "$task_dir/probe.dill" "$task_dir/build.log"; rmdir "$task_dir"' EXIT
printf "import '%s/lib/services/crypto/transfer_signing_domain.dart';\nvoid main() { print(TransferSigningDomain.configured.chainId); }\n" "$PWD" > "$task_dir/probe.dart"
for mode in release profile; do
  mode_args=(-Ddart.vm.product=true -Ddart.vm.profile=false)
  if [[ $mode == profile ]]; then
    mode_args=(-Ddart.vm.product=false -Ddart.vm.profile=true)
  fi
  for chain in unset blank; do
    args=("${mode_args[@]}")
    if [[ $chain == blank ]]; then args+=(-DWRFCOIN_CHAIN_ID=); fi
    if dart compile kernel "${args[@]}" "$task_dir/probe.dart" -o "$task_dir/probe.dill" > "$task_dir/build.log" 2>&1; then
      echo "FAIL: $mode compiled with $chain chain"; exit 1
    fi
    grep -q 'WRFCOIN_CHAIN_ID is required' "$task_dir/build.log"
  done
  for chain in 777 888; do
    dart compile kernel "${mode_args[@]}" -DWRFCOIN_CHAIN_ID="$chain" "$task_dir/probe.dart" -o "$task_dir/probe.dill" > "$task_dir/build.log" 2>&1
    [[ $(dart "$task_dir/probe.dill") == "$chain" ]]
  done
done
dart compile kernel -Ddart.vm.product=false -Ddart.vm.profile=false "$task_dir/probe.dart" -o "$task_dir/probe.dill" > "$task_dir/build.log" 2>&1
[[ $(dart "$task_dir/probe.dill") == 888 ]]
# A build that starts new installs on mainnet must know where mainnet is.
for mode in release profile; do
  mode_args=(-Ddart.vm.product=true -Ddart.vm.profile=false -DWRFCOIN_CHAIN_ID=888)
  if [[ $mode == profile ]]; then
    mode_args=(-Ddart.vm.product=false -Ddart.vm.profile=true -DWRFCOIN_CHAIN_ID=888)
  fi
  for url in unset blank; do
    args=("${mode_args[@]}" -DDEFAULT_NETWORK=mainnet)
    if [[ $url == blank ]]; then args+=(-DMAINNET_API_BASE_URL=); fi
    if dart compile kernel "${args[@]}" "$task_dir/probe.dart" -o "$task_dir/probe.dill" > "$task_dir/build.log" 2>&1; then
      echo "FAIL: $mode compiled with DEFAULT_NETWORK=mainnet and $url MAINNET_API_BASE_URL"; exit 1
    fi
    grep -q 'DEFAULT_NETWORK=mainnet needs MAINNET_API_BASE_URL' "$task_dir/build.log"
  done
  dual=(-DDEFAULT_NETWORK=mainnet -DMAINNET_API_BASE_URL=https://mainnet.example.invalid/api)
  pin="-DMAINNET_GENESIS_HASH=$(printf '1e%.0s' {1..32})"
  worker="-DWRFCOIN_PRESSURE_WORKER_PUBKEY=$(printf 'ab%.0s' {1..32})"
  for missing in MAINNET_GENESIS_HASH WRFCOIN_PRESSURE_WORKER_PUBKEY; do
    keep="$pin"
    if [[ $missing == MAINNET_GENESIS_HASH ]]; then keep="$worker"; fi
    if dart compile kernel "${mode_args[@]}" "${dual[@]}" "$keep" "$task_dir/probe.dart" -o "$task_dir/probe.dill" > "$task_dir/build.log" 2>&1;then
      echo "FAIL: $mode compiled without $missing";exit 1
    fi
    grep -q "Mainnet needs $missing" "$task_dir/build.log"
  done
  if dart compile kernel "${mode_args[@]}" "${dual[@]}" "$pin" "$worker" -DMAINNET_CHAIN_ID=112 "$task_dir/probe.dart" -o "$task_dir/probe.dill" > "$task_dir/build.log" 2>&1;then
    echo "FAIL: $mode accepted a different Mainnet identity";exit 1
  fi
  grep -q "requires MAINNET_CHAIN_ID=111" "$task_dir/build.log"
  dart compile kernel "${mode_args[@]}" "${dual[@]}" "$pin" "$worker" "$task_dir/probe.dart" -o "$task_dir/probe.dill" > "$task_dir/build.log" 2>&1
  [[ $(dart "$task_dir/probe.dill") == 111 ]]
done
echo 'PASS: DEFAULT_NETWORK=mainnet without MAINNET_API_BASE_URL rejected in release and profile'
echo 'PASS: release/profile unset/blank rejected; explicit 777/888 preserved in both modes; debug default 888'
echo 'PASS: native profile needs both independent pins and exactly 111'
