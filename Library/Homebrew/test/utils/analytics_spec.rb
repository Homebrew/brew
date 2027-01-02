# typed: true
# frozen_string_literal: true

require "utils/analytics"
require "formula_installer"
require "cmd/info"
require "api"

RSpec.describe Utils::Analytics do
  describe "::with_wsl_suffix_if_needed" do
    it "adds WSL by default on WSL" do
      allow(OS).to receive(:wsl?).and_return(true)

      expect(described_class.with_wsl_suffix_if_needed("Ubuntu 24.04 LTS")).to eq(
        "Ubuntu 24.04 LTS#{Utils::Analytics::WSL_SUFFIX}",
      )
    end

    it "does not add WSL with an explicit override" do
      expect(described_class.with_wsl_suffix_if_needed("Ubuntu 24.04 LTS", wsl: false)).to eq("Ubuntu 24.04 LTS")
    end

    it "does not add duplicate WSL suffixes" do
      expect(described_class.with_wsl_suffix_if_needed("Ubuntu 24.04 LTS#{Utils::Analytics::WSL_SUFFIX}", wsl: true))
        .to eq("Ubuntu 24.04 LTS#{Utils::Analytics::WSL_SUFFIX}")
    end
  end

  describe "::default_package_tags" do
    let(:ci) { ", CI" if ENV["CI"] }

    it "returns a custom prefix tag when HOMEBREW_PREFIX is a custom prefix", :aggregate_failures do
      expect(Homebrew).to receive(:default_prefix?).and_return(false).at_least(:once)
      expect(described_class.default_package_tags).to have_key(:prefix)
      expect(described_class.default_package_tags[:prefix]).to eq "custom-prefix"
    end

    it "returns the physical processor when HOMEBREW_PREFIX is a custom prefix", :aggregate_failures do
      expect(Homebrew).to receive(:default_prefix?).and_return(false).at_least(:once)
      expect(described_class.default_package_tags).to have_key(:cpu_family)
      expect(described_class.default_package_tags).to have_key(:arch)
      expect(described_class.default_package_tags[:arch]).to eq HOMEBREW_PHYSICAL_PROCESSOR
      expect(described_class.default_package_tags).to have_key(:prefix)
      expect(described_class.default_package_tags[:prefix]).to eq "custom-prefix"
    end

    it "serialises the CPU family in the package tags" do
      allow(Hardware::CPU).to receive(:family).and_return(:armv8_0_a)
      described_class.clear_cache

      expect(described_class.default_package_tags[:cpu_family]).to eq "armv8_0_a"
    end

    it "does not include prefix when HOMEBREW_PREFIX is the default prefix", :aggregate_failures do
      expect(Homebrew).to receive(:default_prefix?).and_return(true).at_least(:once)
      expect(described_class.default_package_tags).to have_key(:prefix)
      expect(described_class.default_package_tags[:prefix]).to eq HOMEBREW_PREFIX.to_s
    end

    it "includes CI when ENV['CI'] is set" do
      ENV["CI"] = "1"
      expect(described_class.default_package_tags).to have_key(:ci)
    end

    it "includes developer when ENV['HOMEBREW_DEVELOPER'] is set", :aggregate_failures do
      expect(Homebrew::EnvConfig).to receive(:developer?).and_return(true)
      expect(described_class.default_package_tags).to have_key(:developer)
    end

    it "includes WSL in the OS tag on WSL" do
      described_class.clear_cache
      allow(OS).to receive(:wsl?).and_return(true)

      expect(described_class.default_package_tags[:os]).to eq("#{HOMEBREW_SYSTEM}#{Utils::Analytics::WSL_SUFFIX}")
    end
  end

  describe "::default_package_fields" do
    it "includes WSL in the OS name and version on WSL" do
      described_class.clear_cache
      allow(OS).to receive(:wsl?).and_return(true)

      expect(described_class.default_package_fields[:os_name_and_version]).to eq("#{OS_VERSION}#{Utils::Analytics::WSL_SUFFIX}")
    end

    it "reports a minimum version when the Homebrew version is not numeric" do
      stub_const("HOMEBREW_VERSION", "unknown")

      expect(described_class.default_package_fields[:version]).to eq(">=4.1.22")
    end
  end

  describe "::report_package_event" do
    let(:f) do
      formula(url: "foo-1.0")
    end
    let(:package_name) { f.name }
    let(:tap_name) { f.tap.name }
    let(:on_request) { false }
    let(:options) { "--HEAD" }

    context "when ENV vars is set" do
      it "returns nil when HOMEBREW_NO_ANALYTICS is true" do
        ENV["HOMEBREW_NO_ANALYTICS"] = "true"
        expect(described_class).not_to receive(:write_influx)
        described_class.report_package_event(:install, package_name:, tap_name:,
          on_request:, options:)
      end

      it "returns nil when HOMEBREW_NO_ANALYTICS_THIS_RUN is true" do
        ENV["HOMEBREW_NO_ANALYTICS_THIS_RUN"] = "true"
        expect(described_class).not_to receive(:write_influx)
        described_class.report_package_event(:install, package_name:, tap_name:,
          on_request:, options:)
      end

      it "returns nil when HOMEBREW_ANALYTICS_DEBUG is true" do
        ENV.delete("HOMEBREW_NO_ANALYTICS_THIS_RUN")
        ENV.delete("HOMEBREW_NO_ANALYTICS")
        ENV["HOMEBREW_ANALYTICS_DEBUG"] = "true"
        expect(described_class).to receive(:write_influx)

        described_class.report_package_event(:install, package_name:, tap_name:,
          on_request:, options:)
      end
    end

    it "passes to the influxdb method" do
      ENV.delete("HOMEBREW_NO_ANALYTICS_THIS_RUN")
      ENV.delete("HOMEBREW_NO_ANALYTICS")
      ENV["HOMEBREW_ANALYTICS_DEBUG"] = "true"
      expect(described_class).to receive(:write_influx).with(
        a_string_including("install,", "on_request=#{on_request}", "package=\"#{package_name}\""),
      ).once
      described_class.report_package_event(:install, package_name:, tap_name:,
          on_request:, options:)
    end
  end

  describe "::report_installs" do
    def formula_installer(name, dependencies: [], on_request: true)
      tap = instance_double(Tap, name: "homebrew/core", should_report_analytics?: true)
      formula = instance_double(Formula, name:, full_name: name, tap:)
      instance_double(FormulaInstaller, formula:, installed_on_request?: on_request, display_options: [],
                                        only_deps?: false, verified_dependency_installers: dependencies)
    end

    def cask_installer(token, download_failed: false, public_tap: true)
      tap = instance_double(Tap, name: "homebrew/cask", should_report_analytics?: public_tap)
      instance_double(Cask::Installer, cask:             instance_double(Cask::Cask, token:, tap:),
                                       download_failed?: download_failed)
    end

    before do
      ENV.delete("HOMEBREW_NO_ANALYTICS_THIS_RUN")
      ENV.delete("HOMEBREW_NO_ANALYTICS")
      allow(Time).to receive(:now).and_return(Time.at(123))
      allow(Random).to receive(:rand).with(1_000_000_000).and_return(4, 5, 6)
      allow(described_class).to receive_messages(default_package_tags: { ci: false }, default_package_fields: {})
    end

    it "sends verified formulae and casks in the same request" do
      expect(described_class).to receive(:deferred_curl).with(anything, array_including(<<~BODY.chomp))
        formula_install,ci=false,on_request=true package="foo",tap_name="homebrew/core" 123000000004
        cask_install,ci=false,on_request=true package="bar",tap_name="homebrew/cask" 123000000005
      BODY

      described_class.report_installs(formulae: [formula_installer("foo")], casks: [cask_installer("bar")])
    end

    it "starts a new request when the next line and its newline would exceed the byte limit" do
      line = 'cask_install,ci=false,on_request=true package="foo",tap_name="homebrew/cask" 123000000004'
      stub_const("Utils::Analytics::INFLUX_MAX_BATCH_BYTES", (2 * line.bytesize) + 1)
      bodies = []
      allow(described_class).to receive(:write_influx) { |body| bodies << body }

      described_class.report_installs(casks: %w[foo bar baz].map { |token| cask_installer(token) })

      expect(bodies.map { |body| body.lines.size }).to eq([2, 1])
    end

    it "gives separate reports within the same second different timestamps" do
      lines = []
      allow(described_class).to receive(:write_influx) { |body| lines << body }

      2.times { described_class.report_installs(casks: [cask_installer("foo")]) }

      expect(lines.map { |line| line.split.last }).to eq(["123000000004", "123000000005"])
    end

    context "with shared dependencies" do
      let(:shared) { formula_installer("shared", on_request: false) }

      let(:bar) { formula_installer("bar", dependencies: [shared]) }

      let(:foo) { formula_installer("foo", dependencies: [shared, formula_installer("bar", on_request: false)]) }

      before { allow(bar).to receive(:display_options).and_return(["--HEAD"]) }

      it "reports shared dependencies once and preserves a requested formula's own options", :aggregate_failures do
        lines = [
          a_string_including("on_request=true", 'package="foo"'),
          a_string_including("on_request=true", 'package="bar"', 'options="--HEAD"'),
          a_string_including("on_request=false", 'package="shared"'),
        ]
        expect(described_class).to receive(:write_influx) { |body| expect(body.lines).to match_array(lines) }
        described_class.report_installs(formulae: [foo, bar])
      end
    end

    it "still reports the other formulae when one formula's receipt is unreadable" do
      unreadable = formula_installer("unreadable")
      allow(unreadable).to receive(:installed_on_request?).and_raise(JSON::ParserError)
      expect(described_class).to receive(:write_influx).with(
        'formula_install,ci=false,on_request=true package="foo",tap_name="homebrew/core" 123000000004',
      )

      described_class.report_installs(formulae: [unreadable, formula_installer("foo")])
    end

    it "leaves out failed downloads and private casks" do
      expect(described_class).to receive(:write_influx).with(
        'cask_install,ci=false,on_request=true package="foo",tap_name="homebrew/cask" 123000000004',
      )
      described_class.report_installs(casks: [
        cask_installer("foo"),
        cask_installer("failed", download_failed: true),
        cask_installer("private", public_tap: false),
      ])
    end
  end

  describe "::report_influx" do
    let(:f) do
      formula(url: "foo-1.0")
    end
    let(:package)  { f.name }
    let(:tap_name) { f.tap.name }
    let(:on_request) { false }

    it "outputs in debug mode" do
      ENV.delete("HOMEBREW_NO_ANALYTICS_THIS_RUN")
      ENV.delete("HOMEBREW_NO_ANALYTICS")
      ENV["HOMEBREW_ANALYTICS_DEBUG"] = "true"
      expect(described_class).to receive(:deferred_curl).once
      described_class.report_influx(:install, { on_request: }, { package:, tap_name: })
    end

    context "with WSL tags" do
      before do
        ENV.delete("HOMEBREW_NO_ANALYTICS_THIS_RUN")
        ENV.delete("HOMEBREW_NO_ANALYTICS")
        allow(Time).to receive(:now).and_return(Time.at(123))
        allow(Random).to receive(:rand).with(1_000_000_000).and_return(4)
      end

      it "escapes WSL tag values for Influx line protocol" do
        data = 'formula_install,os=Linux\ [WSL] os_name_and_version="Ubuntu 24.04 LTS [WSL]" 123000000004'
        expect(described_class).to receive(:deferred_curl).with(anything, array_including("--data-binary", data))
        tags = { os: "Linux#{Utils::Analytics::WSL_SUFFIX}" }
        fields = { os_name_and_version: "Ubuntu 24.04 LTS#{Utils::Analytics::WSL_SUFFIX}" }
        described_class.report_influx(:formula_install, tags, fields)
      end
    end
  end

  describe "::write_influx" do
    it "sends to the dev host when HOMEBREW_INFLUXDB_DEV_HOST is set" do
      ENV["HOMEBREW_INFLUXDB_DEV_HOST"] = "1"
      expect(described_class).to receive(:deferred_curl)
        .with("https://dev.analytics.brew.sh/api/v2/write?bucket=analytics&precision=ns", anything)

      described_class.write_influx("body")
    end
  end

  describe "::debug_reporting?" do
    it "is true when HOMEBREW_INFLUXDB_DEV_HOST is set" do
      ENV.delete("HOMEBREW_ANALYTICS_DEBUG")
      ENV["HOMEBREW_INFLUXDB_DEV_HOST"] = "1"

      expect(described_class.debug_reporting?).to be(true)
    end
  end

  describe "::deferred_curl" do
    it "forwards args and silences subprocess output outside debug mode", :aggregate_failures do
      ENV.delete("HOMEBREW_ANALYTICS_DEBUG")

      allow(Utils::Curl).to receive(:curl_executable).and_return("/usr/bin/curl")
      allow(Utils::Curl).to receive(:curl_args) { |*args, **| args }
      expect(described_class).to receive(:spawn)
        .with("/usr/bin/curl", "--max-time", "3", "--silent", "--output", File::NULL, "https://example.com",
              out: File::NULL, err: File::NULL)
        .and_return(123)
      expect(Process).to receive(:detach).with(123)

      described_class.deferred_curl("https://example.com", ["--max-time", "3"])
    end

    it "does not raise when curl can't be launched" do
      ENV.delete("HOMEBREW_ANALYTICS_DEBUG")
      allow(Utils::Curl).to receive_messages(curl_executable: "/usr/bin/curl", curl_version: Version.new("8.15.0"))
      allow(described_class).to receive(:spawn).and_raise(Errno::ENOENT, "/usr/bin/curl")

      expect { described_class.deferred_curl("https://example.com", ["--max-time", "3"]) }.not_to raise_error
    end

    context "when debugging analytics" do
      before do
        ENV["HOMEBREW_ANALYTICS_DEBUG"] = "1"
        allow(Utils::Curl).to receive(:curl_executable).and_return("/usr/bin/curl")
        allow(Utils::Curl).to receive(:curl_args) { |*args, **| args }
      end

      it "prints the command and the response, keeping the body of a failed request" do
        allow(Utils::Curl).to receive(:curl_supports_fail_with_body?).and_return(true)
        allow(Utils).to receive(:safe_popen_read).and_return("{\"code\":\"invalid\"}\n")

        expect do
          described_class.deferred_curl("https://example.com", ["--max-time", "3"])
        end.to output(<<~EOS).to_stdout
          /usr/bin/curl --max-time 3 --silent --no-fail --fail-with-body "https://example.com"
          {"code":"invalid"}
        EOS
      end

      it "asks an older curl to print the HTTP status after the response", :aggregate_failures do
        allow(Utils::Curl).to receive(:curl_supports_fail_with_body?).and_return(false)
        expect(Utils).to receive(:safe_popen_read)
          .with("/usr/bin/curl", "--max-time", "3", "--silent", "--no-fail", "--write-out",
                a_string_matching(/\A\nHTTP status: .+\n\z/), "https://example.com", err: :out)
          .and_return("response\nHTTP status: 400\n")

        expect { described_class.deferred_curl("https://example.com", ["--max-time", "3"]) }
          .to output(a_string_ending_with("\"https://example.com\"\nresponse\nHTTP status: 400\n")).to_stdout
      end
    end
  end

  describe "::report_build_error" do
    context "when analytics are enabled" do
      let(:err) { BuildError.new(f, "badprg", %w[arg1 arg2], {}) }
      let(:f) { instance_double(Formula, name: "foo", path: "blah", tap:) }
      let(:tap) { instance_double(Tap, name: "homebrew/core", should_report_analytics?: true) }

      before do
        ENV.delete("HOMEBREW_NO_ANALYTICS_THIS_RUN")
        ENV.delete("HOMEBREW_NO_ANALYTICS")
        allow(Time).to receive(:now).and_return(Time.at(123))
        allow(described_class).to receive_messages(default_package_tags: { ci: false }, default_package_fields: {})
      end

      it "reports the formula with its sorted unique options" do
        err.options = %w[--with-b --HEAD --with-b]
        expect(described_class).to receive(:write_influx).with(
          a_string_including("build_error,", 'package="foo",tap_name="homebrew/core",options="--HEAD --with-b"'),
        )

        described_class.report_build_error(err)
      end

      it "does not report an error without a formula" do
        err.formula = nil
        expect(described_class).not_to receive(:write_influx)

        described_class.report_build_error(err)
      end

      it "does not report a formula without a tap" do
        allow(f).to receive(:tap).and_return(nil)
        expect(described_class).not_to receive(:write_influx)

        described_class.report_build_error(err)
      end

      it "does not report a formula from a tap that is excluded from analytics" do
        allow(tap).to receive(:should_report_analytics?).and_return(false)
        expect(described_class).not_to receive(:write_influx)

        described_class.report_build_error(err)
      end
    end

    context "when tap is installed" do
      let(:err) { BuildError.new(f, "badprg", %w[arg1 arg2], {}) }
      let(:f) do
        formula(url: "foo-1.0")
      end

      it "reports event if BuildError raised for a formula with a public remote repository" do
        allow_any_instance_of(Tap).to receive(:custom_remote?).and_return(false)
        expect(described_class).to respond_to(:report_package_event)
        described_class.report_build_error(err)
      end

      it "does not report event if BuildError raised for a formula with a private remote repository" do
        allow_any_instance_of(Tap).to receive(:private?).and_return(true)
        expect(described_class).not_to receive(:report_package_event)
        described_class.report_build_error(err)
      end
    end

    context "when formula does not have a tap" do
      let(:err) { BuildError.new(f, "badprg", %w[arg1 arg2], {}) }
      let(:f) { instance_double(Formula, name: "foo", path: "blah", tap: nil) }

      it "does not report event if BuildError is raised" do
        expect(described_class).not_to receive(:report_package_event)
        described_class.report_build_error(err)
      end
    end

    context "when tap for a formula is not installed" do
      let(:err) { BuildError.new(f, "badprg", %w[arg1 arg2], {}) }
      let(:f) { instance_double(Formula, name: "foo", path: "blah", tap: CoreTap.instance) }

      it "does not report event if BuildError is raised" do
        allow_any_instance_of(Pathname).to receive(:directory?).and_return(false)
        expect(described_class).not_to receive(:report_package_event)
        described_class.report_build_error(err)
      end
    end
  end

  describe "::report_command_run" do
    let(:command) { "audit" }
    let(:options) { "--tap=" }
    let(:command_instance) do
      require "dev-cmd/audit"
      Homebrew::DevCmd::Audit.new(["--tap=homebrew/core"])
    end

    describe "InfluxDB arguments" do
      before do
        ENV.delete("HOMEBREW_NO_ANALYTICS_THIS_RUN")
        ENV.delete("HOMEBREW_NO_ANALYTICS")
        ENV["HOMEBREW_ANALYTICS_DEBUG"] = "true"
      end

      it "passes the arguments to the influxdb method", :aggregate_failures do
        expect(Homebrew::EnvConfig).not_to receive(:non_default_variable?)
        expect(described_class)
          .to receive(:report_influx).with(:command_run, hash_including(command:), hash_including(options:)).once
        described_class.report_command_run(command_instance)
      end
    end

    context "when sampling" do
      before do
        ENV.delete("HOMEBREW_NO_ANALYTICS_THIS_RUN")
        ENV.delete("HOMEBREW_NO_ANALYTICS")
        ENV.delete("HOMEBREW_ANALYTICS_DEBUG")
        ENV.delete("HOMEBREW_INFLUXDB_DEV_HOST")
      end

      it "reports one in ten runs of busy commands with the sample rate" do
        allow(command_instance.class).to receive(:command_name).and_return("list")
        allow(Random).to receive(:rand).with(10).and_return(*0..9)
        expect(described_class).to receive(:report_influx)
          .with(:command_run, hash_including(command: "list"), { options:, sample_rate: "10" })
          .once

        10.times { described_class.report_command_run(command_instance) }
      end

      it "reports every run of other commands" do
        expect(described_class).to receive(:report_influx)
          .with(:command_run, hash_including(command:), { options: })
          .exactly(10)
          .times

        10.times { described_class.report_command_run(command_instance) }
      end

      it "reports every run of busy commands in debug mode" do
        ENV["HOMEBREW_ANALYTICS_DEBUG"] = "1"
        allow(command_instance.class).to receive(:command_name).and_return("list")
        expect(described_class).to receive(:report_influx)
          .with(:command_run, hash_including(command: "list"), { options: })
          .exactly(10)
          .times

        10.times { described_class.report_command_run(command_instance) }
      end
    end

    context "with selected commands" do
      let(:influx_report) do
        receive(:report_influx).with(
          :command_run,
          hash_including(command: "update", env_config: "HOMEBREW_ALLOWED_TAPS", env_config_state: "non_default"),
          hash_including(options:),
        ).once
      end

      before do
        ENV.delete("HOMEBREW_NO_ANALYTICS_THIS_RUN")
        ENV.delete("HOMEBREW_NO_ANALYTICS")
        ENV["HOMEBREW_ANALYTICS_DEBUG"] = "true"
        allow(command_instance.class).to receive(:command_name).and_return("update")
        stub_const("Homebrew::EnvConfig::ANALYTICS_VARIABLES", [:HOMEBREW_ALLOWED_TAPS])
        ENV["HOMEBREW_ALLOWED_TAPS"] = "homebrew/core"
        ENV["HOMEBREW_USER_SET_VARS"] = "HOMEBREW_ALLOWED_TAPS"
      end

      it "samples one environment configuration", :aggregate_failures do
        expect(Homebrew::EnvConfig).to receive(:non_default_variable?).with(:HOMEBREW_ALLOWED_TAPS).and_return(true)

        expect(described_class).to influx_report
        described_class.report_command_run(command_instance)
      end
    end

    context "with variables exported by brew" do
      let(:influx_report) do
        receive(:report_influx).with(
          :command_run,
          hash_including(env_config: "HOMEBREW_ALLOWED_TAPS", env_config_state: "unset"),
          hash_including(options:),
        ).once
      end

      before do
        ENV.delete("HOMEBREW_NO_ANALYTICS_THIS_RUN")
        ENV.delete("HOMEBREW_NO_ANALYTICS")
        ENV["HOMEBREW_ANALYTICS_DEBUG"] = "true"
        allow(command_instance.class).to receive(:command_name).and_return("update")
        stub_const("Homebrew::EnvConfig::ANALYTICS_VARIABLES", [:HOMEBREW_ALLOWED_TAPS])
        ENV["HOMEBREW_ALLOWED_TAPS"] = "homebrew/core"
        ENV["HOMEBREW_USER_SET_VARS"] = ""
      end

      it "reports them as unset" do
        expect(described_class).to influx_report
        described_class.report_command_run(command_instance)
      end
    end
  end

  describe "::report_test_bot_test" do
    let(:command) { "install wget" }
    let(:passed) { true }

    it "passes to the influxdb method" do
      ENV.delete("HOMEBREW_NO_ANALYTICS_THIS_RUN")
      ENV.delete("HOMEBREW_NO_ANALYTICS")
      ENV["HOMEBREW_ANALYTICS_DEBUG"] = "true"
      ENV["HOMEBREW_TEST_BOT_ANALYTICS"] = "true"
      expect(described_class).to receive(:report_influx).with(
        :test_bot_test,
        hash_including(passed:),
        hash_including(command:),
      ).once
      described_class.report_test_bot_test(command, passed)
    end
  end

  specify "::table_output" do
    results = { "ack" => 10, "wget" => 100 }
    expect { described_class.table_output("install", "30", results) }
      .to output(/110 |  100.00%/).to_stdout
      .and not_to_output.to_stderr
  end

  describe "::table_output with options" do
    it "uses a custom name column heading" do
      expect { described_class.table_output("install", "30", { "ack" => 10 }, name_header: "Package") }
        .to output(/^Index \| Package +\| Count \|  Percent$/).to_stdout
    end

    it "prints zero percentages when nothing was counted" do
      expect { described_class.table_output("install", "30", { "ack" => 0 }) }
        .to output(/^1 +\| ack +\| +0 \| +0\.00%$/).to_stdout
    end
  end

  describe "::output" do
    let(:args) { Homebrew::Cmd::Info.new(["--analytics"]).args }
    let(:items) do
      [
        { "formula" => "wget", "count" => "1,000" },
        { "formula" => "wget --HEAD", "count" => "100" },
        { "formula" => "wgetpaste", "count" => "10" },
      ]
    end

    before do
      allow(Homebrew::API::Analytics).to receive(:fetch).with("install", "30").and_return({ "items" => items })
    end

    it "prints formula installs over the last 30 days by default" do
      expect { described_class.output(args:) }.to output(
        /^==> install \(30 days\)\nIndex \| Name \(with options\) +\|.*^1 +\| wget +\| 1,000 \| +90\.09%$/m,
      ).to_stdout
    end

    it "only counts the filtered formula and its option variants" do
      expect { described_class.output(args:, filter: "wget") }
        .to output(/^Total \| +\| 1,100 \| +100\.00%$/).to_stdout
    end

    it "reports a filter that matches nothing" do
      expect { described_class.output(args:, filter: "curl") }
        .to output(/No results matching `curl` found!/).to_stderr
        .and not_to_output.to_stdout
    end

    it "prints nothing when there are no items" do
      items.clear

      expect { described_class.output(args:) }.not_to output.to_stdout
    end

    it "prints nothing when the analytics request fails" do
      allow(Homebrew::API::Analytics).to receive(:fetch).and_raise(ArgumentError, "No file found")

      expect { described_class.output(args:) }.not_to output.to_stdout
    end

    it "lists OS versions under a macOS version heading" do
      allow(Homebrew::API::Analytics).to receive(:fetch).with("os-version", "30")
                                                        .and_return({ "items" => [{ "os_version" => "macOS 26",
                                                                                    "count"      => "5" }] })
      os_version_args = Homebrew::Cmd::Info.new(["--analytics", "--category=os-version"]).args

      expect { described_class.output(args: os_version_args) }
        .to output(/^Index \| macOS Version +\|.*^1 +\| macOS 26 +\|/m).to_stdout
    end

    it "lists cask installs under a token heading for the requested number of days" do
      allow(Homebrew::API::Analytics).to receive(:fetch).with("cask-install", "90")
                                                        .and_return({ "items" => [{ "cask"  => "firefox",
                                                                                    "count" => "7" }] })
      cask_args = Homebrew::Cmd::Info.new(["--analytics", "--category=cask-install", "--days=90"]).args

      expect { described_class.output(args: cask_args) }
        .to output(/^==> cask-install \(90 days\)\nIndex \| Token +\|.*^1 +\| firefox +\|/m).to_stdout
    end
  end

  describe "::output_analytics" do
    let(:analytics) do
      {
        "install"            => { "30d" => { "wget" => 1_000, "wget --HEAD" => 500 }, "90d" => { "wget" => 3_000 } },
        "install_on_request" => { "30d" => { "wget" => 900 } },
      }
    end

    it "summarises each category by default" do
      args = Homebrew::Cmd::Info.new(["wget"]).args

      expect { described_class.output_analytics(analytics, args:) }.to output(<<~EOS).to_stdout
        ==> Analytics
        install: 1,500 (30 days), 3,000 (90 days)
        install-on-request: 900 (30 days)
      EOS
    end

    it "prints a table for every category and period with --analytics" do
      args = Homebrew::Cmd::Info.new(["--analytics", "wget"]).args

      expect { described_class.output_analytics(analytics, args:) }.to output(
        /\A==>\ Analytics\n
         ==>\ install\ \(30\ days\)\n[^=]+
         ==>\ install\ \(90\ days\)\n[^=]+
         ==>\ install-on-request\ \(30\ days\)\n[^=]+\z/x,
      ).to_stdout
    end

    it "only prints the table for the requested category and period" do
      args = Homebrew::Cmd::Info.new(["--analytics", "--days=90", "--category=install", "wget"]).args

      expect { described_class.output_analytics(analytics, args:) }
        .to output(/\A==> Analytics\n==> install \(90 days\)\n[^=]+\z/).to_stdout
    end
  end

  describe "::formula_output" do
    let(:analytics) { { "install" => { "30d" => { "wget" => 1_500 } } } }
    let(:args) { Homebrew::Cmd::Info.new(["wget"]).args }
    let(:wget) { instance_double(Formula, name: "wget") }

    before do
      ENV.delete("HOMEBREW_NO_ANALYTICS")
      ENV.delete("HOMEBREW_NO_GITHUB_API")
      allow(Homebrew::API).to receive(:formula_name?).with("wget").and_return(true)
    end

    it "summarises the formula's analytics" do
      allow(Homebrew::API::Analytics).to receive(:formula_analytics).with("wget").and_return(analytics)

      expect { described_class.formula_output(wget, args:) }
        .to output("==> Analytics\ninstall: 1,500 (30 days)\n").to_stdout
    end

    it "prints nothing when the formula has no analytics" do
      allow(Homebrew::API::Analytics).to receive(:formula_analytics).with("wget").and_return(nil)

      expect { described_class.formula_output(wget, args:) }.not_to output.to_stdout
    end

    it "prints nothing when the analytics request fails" do
      allow(Homebrew::API::Analytics).to receive(:formula_analytics).and_raise(ArgumentError, "No file found")

      expect { described_class.formula_output(wget, args:) }.not_to output.to_stdout
    end
  end

  describe "::cask_output" do
    let(:analytics) { { "install" => { "30d" => { "firefox" => 2_500 } } } }
    let(:args) { Homebrew::Cmd::Info.new(["firefox"]).args }
    let(:firefox) { instance_double(Cask::Cask, token: "firefox") }

    before do
      ENV.delete("HOMEBREW_NO_ANALYTICS")
      ENV.delete("HOMEBREW_NO_GITHUB_API")
      allow(Homebrew::API).to receive(:cask_token?).with("firefox").and_return(true)
    end

    it "summarises the cask's analytics" do
      allow(Homebrew::API::Analytics).to receive(:cask_analytics).with("firefox").and_return(analytics)

      expect { described_class.cask_output(firefox, args:) }
        .to output("==> Analytics\ninstall: 2,500 (30 days)\n").to_stdout
    end

    it "prints nothing when the cask has no analytics" do
      allow(Homebrew::API::Analytics).to receive(:cask_analytics).with("firefox").and_return(nil)

      expect { described_class.cask_output(firefox, args:) }.not_to output.to_stdout
    end

    it "prints nothing when the analytics request fails" do
      allow(Homebrew::API::Analytics).to receive(:cask_analytics).and_raise(ArgumentError, "No file found")

      expect { described_class.cask_output(firefox, args:) }.not_to output.to_stdout
    end
  end

  describe "::enable!" do
    before do
      Homebrew::Settings.clear_cache
      HOMEBREW_REPOSITORY.cd { system "git", "init", "--quiet" }
      ENV.delete("HOMEBREW_NO_ANALYTICS")
    end

    it "turns analytics back on and forgets the previous UUID", :aggregate_failures do
      described_class.disable!
      Homebrew::Settings.write :analyticsuuid, "previous-uuid"

      expect { described_class.enable! }.to change(described_class, :disabled?).from(true).to(false)
      expect(Homebrew::Settings.read(:analyticsuuid)).to be_nil
    end

    it "marks the analytics messages as displayed" do
      expect { described_class.enable! }.to change(described_class, :messages_displayed?).from(false).to(true)
    end
  end

  describe "::output_github_packages_downloads" do
    let(:analytics) { { "install" => { "30d" => { "wget" => 750_000, "wget --HEAD" => 500 } } } }
    let(:args) { Homebrew::Cmd::Info.new(["--github-packages-downloads", "wget"]).args }
    let(:wget) { instance_double(Formula, name: "wget", core_formula?: true) }

    it "outputs package totals and their ratio to analytics install events" do
      allow(GitHubPackages).to receive(:downloads).with("wget").and_return(
        GitHubPackages::Downloads.new(source: "https://github.com/example", all_time: 22_776_486,
                                      last_30_days: 1_501_000, start_date: "2026-09-23", end_date: "2026-10-23",
                                      fetched_at: "2026-10-23T12:00:00Z"),
      )

      expect { described_class.output_github_packages_downloads(wget, analytics, args:) }
        .to output(
          include("GitHub Packages downloads (since Bintray migration): 22,776,486",
                  "GitHub Packages downloads (30 days): 1,501,000",
                  "Downloads / analytics install events (30 days): 2.00x (750,500 events)"),
        ).to_stdout
    end

    it "warns instead of reporting missing download counts as zero" do
      allow(GitHubPackages).to receive(:downloads).with("wget").and_return(nil)

      expect { described_class.output_github_packages_downloads(wget, analytics, args:) }
        .to output(/Failed to fetch GitHub Packages downloads for: wget/).to_stderr
        .and not_to_output.to_stdout
    end
  end
end
