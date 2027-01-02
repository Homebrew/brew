# typed: true
# frozen_string_literal: true

require "cmd/config"
require "cmd/shared_examples/args_parse"

RSpec.describe Homebrew::Cmd::Config do
  let(:windows_cmd) do
    cmd = mktmpdir/"cmd.exe"
    cmd.write("")
    cmd.chmod(0755)
    cmd
  end

  it_behaves_like "parseable arguments"

  it "prints information about the current Homebrew configuration", :integration_test do
    expect { brew "config" }
      .to output(/HOMEBREW_VERSION: #{Regexp.escape HOMEBREW_VERSION}/o).to_stdout
      .and not_to_output.to_stderr
      .and be_a_success
  end

  context "when it was stale at refresh time" do
    let(:messages) do
      Array.new(3) do
        out = StringIO.new
        SystemConfig.core_tap_config(out)
        out.string
      end
    end

    before do
      allow(Homebrew::EnvConfig).to receive(:no_install_from_api?).and_return(false)
      allow(OS).to receive(:third_party_homebrew).and_return(OS::ThirdPartyHomebrew.new(api_delay_hours: 48))
      allow(Homebrew::API).to receive(:cached_packages_delay_hours).and_return(nil, 47, 48)
      allow(SystemConfig).to receive(:dump_tap_config)
    end

    it "reports a delayed package feed only" do
      expect(messages).to eq(["", "", <<~EOS])
        Package metadata was 48 hours old at the last API refresh.
        A proxy or mirror may be delaying updates. A cooldown this long can leave
        your system exposed for 48 more hours after Homebrew publishes a zero-day fix
        for an installed package.
      EOS
    end
  end

  context "for both core taps" do
    before do
      cache = mktmpdir/"packages.jws.json"
      cache.write("{}")
      FileUtils.touch cache, mtime: Time.utc(2026, 11, 10, 12, 34)
      allow(Homebrew::API::Internal).to receive(:cached_packages_json_file_path).and_return(cache)
    end

    it "reports the current packages cache refresh time" do
      out = StringIO.new

      SystemConfig.core_tap_config(out)

      expect(out.string.lines.grep(/tap JSON:/)).to eq([
        "Core tap JSON: 10 Nov 12:34 UTC\n",
        "Core cask tap JSON: 10 Nov 12:34 UTC\n",
      ])
    end
  end

  it "disables HOMEBREW_CASK_OPTS_REQUIRE_SHA" do
    ENV["HOMEBREW_USER_SET_VARS"] = "HOMEBREW_CASK_OPTS_REQUIRE_SHA"
    ENV["HOMEBREW_CASK_OPTS_REQUIRE_SHA"] = "1"

    expect { SystemConfig.homebrew_env_config(StringIO.new) }
      .to raise_error(MethodDeprecatedError, /HOMEBREW_CASK_OPTS_REQUIRE_SHA.*disabled/)
  end

  context "with non-default values" do
    let(:output) { StringIO.new }

    before do
      Homebrew::EnvConfig::ENVS.each_key { |env| ENV.delete(env.to_s) }
      ENV["HOMEBREW_USER_SET_VARS"] = "HOMEBREW_API_AUTO_UPDATE_SECS HOMEBREW_BUNDLE_DESCRIBE " \
                                      "HOMEBREW_CURL_RETRIES HOMEBREW_REQUIRE_TAP_TRUST"
      ENV["HOMEBREW_API_AUTO_UPDATE_SECS"] = "450"
      ENV["HOMEBREW_BUNDLE_DESCRIBE"] = "false"
      ENV["HOMEBREW_CURL_RETRIES"] = "4"
      ENV["HOMEBREW_REQUIRE_TAP_TRUST"] = "1"
      ENV["HOMEBREW_EDITOR"] = "vim"

      SystemConfig.homebrew_env_config(output)
    end

    it "prints only environment variables" do
      env_config = output.string.lines.select do |line|
        Homebrew::EnvConfig::ENVS.key?(line.partition(":").first.to_sym)
      end
      expect(env_config).to eq([
        "HOMEBREW_BUNDLE_DESCRIBE: false\n",
        "HOMEBREW_CURL_RETRIES: 4\n",
      ])
    end
  end

  context "with the Metal Toolchain", :needs_macos do
    # It is memoised for the life of a process.
    def forget_metal_toolchain
      memo = :@metal_toolchain
      SystemConfig.remove_instance_variable(memo) if SystemConfig.instance_variable_defined?(memo)
    end

    before do
      forget_metal_toolchain
      allow(Hardware::CPU).to receive(:arm64?).and_return(true)
      allow(MacOS::Xcode).to receive_messages(installed?: true, version: Version.new("26.0"))
      allow(SystemConfig).to receive(:config_sections).and_return([:macos_config])
    end

    after { forget_metal_toolchain }

    it "prints its version and build" do
      output = StringIO.new
      allow(SystemCommand).to receive(:run).and_call_original
      allow(SystemCommand).to receive(:run).with("xcrun", hash_including(args: ["--find", "metal"])).and_return(
        instance_double(SystemCommand::Result, success?: true,
                                               stdout:   "/Volumes/MetalToolchain-v17.2.54.0/usr/bin/metal\n"),
      )

      SystemConfig.dump_verbose_config(output)

      expect(output.string).to include("Metal Toolchain: 17.0 (17B54)\n")
    end
  end

  it "prints an unknown Command Line Tools version", :needs_macos do
    output = StringIO.new

    allow(OS::Mac::CLT).to receive_messages(installed?: true, version: Version::NULL)
    allow(SystemConfig).to receive(:config_sections).and_return([:macos_config])

    SystemConfig.dump_verbose_config(output)

    expect(output.string).to include("CLT: unknown\n")
  end

  context "for WSL" do
    before do
      allow(OS).to receive(:wsl?).and_return(true)
      stub_const("ORIGINAL_PATHS", [windows_cmd.dirname])
      allow(Utils).to receive(:popen_read)
        .with(windows_cmd, "/d", "/c", "reg", "query", "HKLM\\SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion",
              err: :close)
        .and_return(<<~EOS)
          HKEY_LOCAL_MACHINE\\SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion
              ProductName    REG_SZ    Windows 10 Pro
              DisplayVersion    REG_SZ    25H2
              CurrentBuildNumber    REG_SZ    26200
              UBR    REG_DWORD    0x2109
        EOS
    end

    it "reads the Windows version", :needs_linux do
      expect(SystemConfig.windows_version).to eq("Windows 11 Pro (25H2) [26200.8457]")
    end
  end

  context "for config output on WSL" do
    let!(:output) { StringIO.new }

    before do
      allow(OS).to receive(:wsl?).and_return(true)
      allow(OS::Linux).to receive_messages(os_version: "Ubuntu 24.04.3 LTS", wsl_version: Version.new("2"))
      allow(SystemConfig).to receive_messages(
        homebrew_config:      nil,
        core_tap_config:      nil,
        homebrew_env_config:  nil,
        hardware:             nil,
        host_software_config: nil,
        windows_version:      "Windows 11 Pro (25H2) [26200.8457]",
      )

      SystemConfig.dump_verbose_config(output)
    end

    it "prints the Windows version", :needs_linux do
      expect(output.string).to include("Windows: Windows 11 Pro (25H2) [26200.8457]\n")
    end
  end

  it "prints the Landlock ABI in config output", :needs_linux do
    output = StringIO.new

    allow(Sandbox::Landlock).to receive(:kernel_abi_version).and_return(6)
    allow(SystemConfig).to receive_messages(
      homebrew_config:      nil,
      core_tap_config:      nil,
      homebrew_env_config:  nil,
      hardware:             nil,
      host_software_config: nil,
    )

    SystemConfig.dump_verbose_config(output)

    expect(output.string).to include("Landlock ABI: 6\n")
  end

  it "omits the host Ruby when it is running `brew`", :needs_linux do
    output = StringIO.new
    stub_const("RUBY_PATH", Pathname("/usr/bin/ruby"))
    allow(SystemConfig).to receive(:config_sections).and_return([:linux_config])

    SystemConfig.dump_verbose_config(output)

    expect(output.string).not_to include("/usr/bin/ruby:")
  end

  describe "config sections" do
    let!(:output) { StringIO.new }

    before do
      allow(SystemConfig).to receive(:config_sections).and_return([:homebrew_config, :host_software_config])
      allow(SystemConfig).to receive(:homebrew_config) do |io|
        sleep(0.01)
        io.puts "first"
      end
    end

    it "prints the sections in order" do
      allow(SystemConfig).to receive(:host_software_config) { |io| io.puts "second" }

      SystemConfig.dump_verbose_config(output)

      expect(output.string).to eq("first\nsecond\n")
    end
  end

  it "does not print HOMEBREW_EVAL_ALL unless it is directly set" do
    output = StringIO.new

    with_env(HOMEBREW_REQUIRE_TAP_TRUST: nil, HOMEBREW_EVAL_ALL: nil) do
      SystemConfig.homebrew_env_config(output)
    end

    expect(output.string).not_to include("HOMEBREW_EVAL_ALL")
  end
end
