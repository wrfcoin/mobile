# Exercise the real Fastfile with synthetic settings and no build or DNS.
def default_platform(*) end
def desc(*) end
def lane(*) end
def platform(*) end
module UI
  def self.user_error!(text)
    raise ArgumentError, text
  end
end
load File.expand_path("../fastlane/Fastfile", __dir__)

def sh(*args)
  return if args == ["bash", "scripts/validate-release-tls-pins.sh"]
  raise "unexpected command" unless args.first(2) == ["bash", "scripts/validate-release-api-host.sh"]
  $checked << args.last
end

def flags(default, main, required = nil, test_chain = "888", worker = "ab" * 32, genesis = "1e" * 32)
  ENV.replace({
    "WRFCOIN_API_BASE_URL" => "https://testnet.example.org/api",
    "WRFCOIN_PRESSURE_WORKER_PUBKEY" => worker,
    "MAINNET_GENESIS_HASH" => genesis,
    "WRFCOIN_CHAIN_ID" => test_chain, "WRFCOIN_TLS_PIN_SET" => "fixture",
    "DEFAULT_NETWORK" => default, "MAINNET_API_BASE_URL" => main,
    "REQUIRE_MAINNET" => required
  }.compact)
  $checked = []
  Shellwords.split(release_dart_defines)
end

url = "https://mainnet.example.org/api"
failures = []
[[nil, nil, "testnet"], ["testnet", url, "testnet"], ["mainnet", url, "mainnet"]].each do |default, main, expected|
  args = flags(default, main)
  failures << "default" unless args.include?("--dart-define=DEFAULT_NETWORK=#{expected}")
  failures << "chain" unless args.include?("--dart-define=WRFCOIN_CHAIN_ID=888")
  failures << "worker pin" unless args.include?("--dart-define=WRFCOIN_PRESSURE_WORKER_PUBKEY=#{"ab" * 32}") == !main.nil?
  failures << "block-one pin" unless args.include?("--dart-define=MAINNET_GENESIS_HASH=#{"1e" * 32}") == !main.nil?
  expected_urls = main ? ["--dart-define=MAINNET_API_BASE_URL=#{main}"] : []
  failures << "endpoint" unless args.grep(/MAINNET_API_BASE_URL=/) == expected_urls
  failures << "host check" unless $checked == ["https://testnet.example.org/api", main].compact
end
[["mainnet", nil], ["mainnet", "  "], ["testnet", nil, "true"],
 ["unknown", url], ["mainnet", "http://mainnet.example.org/api"],
 ["testnet", url + "?a=1"], ["mainnet", "https://testnet.example.org/api"],
 ["testnet", nil, "typo"]].each_with_index do |params, i|
  begin
    flags(*params)
    failures << "invalid case #{i}"
  rescue ArgumentError
    # Expected release refusal.
  end
end
# The legacy setting selects Testnet even when Mainnet is the default.
%w[777 888].each do |id|
  args = flags("mainnet", url, "true", id)
  failures << "testnet id changed" unless args.include?("--dart-define=WRFCOIN_CHAIN_ID=#{id}")
end
%w[111 0111 0888 999].each do |id|
  begin
    flags("mainnet", url, "true", id)
    failures << "accepted invalid Testnet id #{id}"
  rescue ArgumentError => e
    raise unless e.message.include?("WRFCOIN_CHAIN_ID")
  end
end
[nil, "", "00" * 32, "AB" * 32, "not-a-public-key"].each do |bad|
  begin
    flags("testnet", url, "true", "888", bad)
    failures << "accepted a missing or malformed Mainnet worker pin"
  rescue ArgumentError => e
    raise unless e.message.include?("WRFCOIN_PRESSURE_WORKER_PUBKEY")
  end
end
[nil, "", "00" * 32, "11" * 31, "12" * 33, "invalid", "ab" * 32].each do |bad|
  begin
    flags("mainnet", url, "true", "888", "ab" * 32, bad)
    failures << "accepted missing or misbound genesis"
  rescue ArgumentError => e
    raise unless e.message.include?("MAINNET_GENESIS_HASH")
  end
end
workflow = File.read(File.expand_path("../.github/workflows/mobile-release.yml", __dir__))
%w[MAINNET_GENESIS_HASH WRFCOIN_PRESSURE_WORKER_PUBKEY].each do |variable|
  expected = variable + ': $' + '{{ vars.' + variable + ' }}'
  failures << "missing release variable #{variable}" unless workflow.lines.any? { |line| line.strip == expected }
end
abort failures.join(", ") unless failures.empty?
puts "Release networks OK (5 valid configurations, 24 refusals, both workflow inputs)"
