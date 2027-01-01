# typed: strict
# frozen_string_literal: true

require "utils/analytics/influx"
require "json"
require "utils/analytics"

RSpec.describe Utils::Analytics::Influx do
  describe "#format_os_version_dimension" do
    it "formats retired macOS versions" do
      expect(described_class.new.format_os_version_dimension("10.15.7"))
        .to eq("macOS Catalina (10.15)")
    end

    it "normalizes Big Sur compatibility versions" do
      expect(described_class.new.format_os_version_dimension("10.16.0"))
        .to eq("macOS Big Sur (11)")
    end

    it "formats retired OS X versions" do
      expect(described_class.new.format_os_version_dimension("10.11.6"))
        .to eq("OS X El Capitan (10.11)")
    end

    it "formats unknown legacy macOS versions" do
      expect(described_class.new.format_os_version_dimension("10.10.5")).to eq("OS X 10.10")
    end

    it "formats unknown future macOS versions" do
      expect(described_class.new.format_os_version_dimension("28.0")).to eq("macOS 28")
    end

    it "does not format malformed macOS versions" do
      expect(described_class.new.format_os_version_dimension("10.15.invalid")).to eq("10.15.invalid")
    end

    it "formats Debian point releases as major releases" do
      expect(described_class.new.format_os_version_dimension("Debian GNU/Linux 12.11")).to eq("Debian 12")
    end

    it "formats Debian major releases" do
      expect(described_class.new.format_os_version_dimension("Debian GNU/Linux 12")).to eq("Debian 12")
    end

    it "preserves WSL in formatted Linux versions" do
      expect(described_class.new.format_os_version_dimension(
               "Ubuntu 24.04.3 LTS#{Utils::Analytics::WSL_SUFFIX}",
             )).to eq("Ubuntu 24.04 LTS#{Utils::Analytics::WSL_SUFFIX}")
    end

    test_each_hash({
      "Ubuntu 23.10.1"                              => "Ubuntu 23.10",
      "CentOS Stream 9"                             => "CentOS Stream 9",
      "Fedora Linux 42.20250601.0 (Silverblue)"     => "Fedora Linux 42",
      "KDE neon User Edition 6.3"                   => "KDE neon 6.3",
      "Amazon Linux 2023.7.20250512"                => "Amazon Linux 2023",
      "Armbian 25.02.1 Bookworm"                    => "Armbian 25.2 bookworm",
      "Fedora Linux Rawhide.20250601.n.0"           => "Fedora Linux Rawhide",
      "Red Hat Enterprise Linux CoreOS 418.94.2025" => "Red Hat Enterprise Linux CoreOS 418.94",
      "Bluefin 42.20250601.0"                       => "Bluefin 42",
    }) do |dimension, formatted|
      it "formats #{dimension} as #{formatted}" do
        expect(described_class.new.format_os_version_dimension(dimension)).to eq(formatted)
      end
    end
  end

  context "with a pinned Python version and uv installed" do
    sig { returns(Utils::Analytics::Influx) }
    subject(:influx) { described_class.new }

    sig { returns(Pathname) }
    let(:uv) { mktmpdir/"uv" }

    before do
      ENV["HOME"] = mktmpdir.to_s
      analytics_root = mktmpdir
      (analytics_root/".python-version").write("3.14\n")
      allow(influx).to receive(:formula_analytics_root).and_return(analytics_root)
      uv.write <<~SH
        #!/bin/sh
        echo "$UV_PROJECT_ENVIRONMENT: $*" >"$0.log"
      SH
      uv.chmod 0755
      stub_const("ORIGINAL_PATHS", [uv.dirname])
    end

    describe "#venv_python" do
      it "is inside the environment for that version" do
        expect(influx.venv_python.to_s).to eq("#{Dir.home}/.brew-formula-analytics/vendor/python/3.14/bin/python")
      end
    end

    describe "#setup_python" do
      it "syncs the locked project into the environment for that version" do
        influx.setup_python

        expect(Pathname("#{uv}.log").read).to eq(
          "#{Dir.home}/.brew-formula-analytics/vendor/python/3.14: " \
          "sync --frozen --project #{influx.formula_analytics_root}\n",
        )
      end

      it "removes the environments of other Python versions" do
        stale_environment = influx.venv_root.dirname/"3.13"
        (stale_environment/"bin").mkpath

        expect { influx.setup_python }.to change(stale_environment, :exist?).from(true).to(false)
      end

      it "exits with installation instructions when uv is not in the original PATH" do
        stub_const("ORIGINAL_PATHS", [])

        expect { influx.setup_python }.to raise_error(SystemExit).and output(/`uv` is required/).to_stderr
      end
    end
  end

  describe "#package_renames" do
    it "does not load tap metadata for non-package dimensions" do
      allow(Tap).to receive(:all).and_raise("Unexpected tap metadata read")

      expect(described_class.new.package_renames("env_config")).to eq({})
    end

    it "qualifies renames and short migration destinations from official taps" do
      tap = Tap.fetch("homebrew/old")
      allow(Tap).to receive(:all).and_return([tap, Tap.fetch("user/tap")])
      allow(tap).to receive_messages(formula_renames: { "old" => "new" },
                                     tap_migrations:  { "moved" => "homebrew/core", "renamed" => "user/tap/new" })
      allow(Tap.fetch("user/tap")).to receive(:tap_migrations).and_raise("Unexpected third-party metadata read")

      expect(described_class.new.package_renames(:formula)).to eq(
        "homebrew/old/old"     => "homebrew/old/new",
        "homebrew/old/moved"   => "homebrew/core/moved",
        "homebrew/old/renamed" => "user/tap/new",
      )
    end
  end

  describe "#query_category" do
    it "rejects an empty formula installation report" do
      command = described_class.new
      allow(command).to receive(:each_influx_record)

      expect { command.query_category(:formula_install, days_ago: 30, all_core_formulae_json: false) }
        .to raise_error(SystemExit).and output(/No data returned/).to_stderr
    end
  end

  describe "#record_dimension" do
    it "stops following package renames when a name repeats" do
      package_renames = { "homebrew/core/a" => "homebrew/core/b", "homebrew/core/b" => "homebrew/core/a" }
      record = { "package" => "a", "tap_name" => "homebrew/core" }

      expect(described_class.new.record_dimension(
               record, :formula_install, Utils::Analytics::Influx::DEFAULT_CATEGORY_DIMENSIONS, package_renames:
             )).to eq("a")
    end

    sig {
      params(category: Symbol, record: T::Hash[String, T.nilable(T.any(Integer, String))]).returns(T.nilable(String))
    }
    def dimension_for(category, record)
      dimensions = Utils::Analytics::Influx::CATEGORY_DIMENSIONS.fetch(category)
      described_class.new.record_dimension(record, category, dimensions, package_renames: {})
    end

    it "labels developer usage with both developer settings" do
      expect(dimension_for(:homebrew_devcmdrun_developer, { "devcmdrun" => "true", "developer" => "false" }))
        .to eq("devcmdrun=true HOMEBREW_DEVELOPER=false")
    end

    it "names the macOS release for OS versions" do
      expect(dimension_for(:os_versions, { "os_name_and_version" => "macOS 15.5" })).to eq("macOS Sequoia (15)")
    end

    it "sorts the options of a command run" do
      expect(dimension_for(:command_run_options, { "command" => "install", "options" => "--verbose --debug" }))
        .to eq("install --debug --verbose")
    end

    it "describes a test-bot step with its platform and result" do
      record = { "command" => "test foo", "os" => "macOS", "arch" => "arm64", "passed" => "true" }

      expect(dimension_for(:test_bot_test, record)).to eq("test foo (macOS arm64) (PASSED)")
    end
  end

  describe "#query" do
    context "with a period longer than the available analytics" do
      sig { returns(Utils::Analytics::Influx) }
      subject(:command) { described_class.new }

      before do
        ENV.delete("HOMEBREW_NO_ANALYTICS")
        ENV["HOMEBREW_INFLUXDB_TOKEN"] = "token"
        allow(command).to receive(:each_influx_record) do |query, &block|
          queries << query
          block.call({ "command" => "install", "count" => 1 })
        end
      end

      sig { returns(T::Array[String]) }
      let(:queries) { [] }

      it "limits the query to the days since analytics started", :aggregate_failures do
        allow(Date).to receive(:today).and_return(Date.new(2023, 4, 26))

        expect { command.query(categories: [:command_run], days_ago: 90) }
          .to output(/Analytics started 2023-03-27/).to_stderr
        expect(queries).to contain_exactly(a_string_including("INTERVAL '30 day'"))
      end

      it "limits the query to the year that analytics are retained for", :aggregate_failures do
        expect { command.query(categories: [:command_run], days_ago: 400) }
          .to output(/Analytics are only retained for 1 year/).to_stderr
        expect(queries).to contain_exactly(a_string_including("INTERVAL '365 day'"))
      end

      it "counts each sampled command as many times as its sample rate" do
        command.query(categories: [:command_run])

        count = %q(SUM(CASE WHEN "sample_rate" = '10' THEN 10 ELSE 1 END) AS "count")
        expect(queries).to contain_exactly(a_string_including("#{count} FROM \"command_run\""))
      end

      it "counts other events once" do
        command.query(categories: [:test_bot_test])

        expect(queries).to contain_exactly(a_string_including('COUNT(*) AS "count" FROM "test_bot_test"'))
      end
    end

    context "without preloaded tap classes" do
      before do
        ENV.delete("HOMEBREW_NO_ANALYTICS")
        ENV.delete("HOMEBREW_NO_INSTALL_FROM_API")
        ENV["HOMEBREW_INFLUXDB_TOKEN"] = "token"
      end

      it "queries package analytics" do
        stdout, stderr, status = Open3.capture3(
          *HOMEBREW_RUBY_EXEC_ARGS, "-I", HOMEBREW_LIBRARY_PATH, "-rglobal", "-e", <<~RUBY
            require "api"
            require "utils/analytics/influx"

            module Homebrew::API
              def self.formula_renames = { "old-name" => "new-name" }
              def self.cask_renames = { "old-name" => "new-name" }
              def self.formula_tap_migrations = {}
              def self.cask_tap_migrations = {}
            end

            influx = Utils::Analytics::Influx.new
            def influx.each_influx_record(query)
              tap = query.include?('FROM "cask_install"') ? "homebrew/cask" : "homebrew/core"
              yield({ "package" => "old-name", "tap_name" => tap, "count" => 2 })
              yield({ "package" => "new-name", "tap_name" => tap, "count" => 3 })
            end

            puts JSON.generate(influx.query(categories: [:formula_install, :cask_install]).map { |report| report[:items] })
          RUBY
        )
        raise stderr unless status.success?

        expect(JSON.parse(stdout)).to eq([
          [{ "number" => 1, "formula" => "new-name", "count" => "5", "percent" => "100" }],
          [{ "number" => 1, "cask" => "new-name", "count" => "5", "percent" => "100" }],
        ])
      end
    end

    context "with platform dimensions" do
      before do
        ENV.delete("HOMEBREW_NO_ANALYTICS")
        ENV["HOMEBREW_INFLUXDB_TOKEN"] = "token"
      end

      it "anonymises custom prefixes while preserving standard prefixes case-insensitively" do
        command = described_class.new
        allow(command).to receive(:each_influx_record)
          .and_yield({ "prefix" => "/OPT/HOMEBREW", "os" => "macOS", "arch" => "arm64", "count" => 1 })
          .and_yield({ "prefix" => "/private/user/brew", "os" => "Linux", "arch" => "x86_64", "count" => 2 })

        expect(command.query(categories: [:homebrew_prefixes]).fetch(0).fetch(:items)).to eq([
          { number: 1, "prefix" => "custom-prefix (Linux x86_64)", count: "2", percent: "66.67" },
          { number: 2, "prefix" => "/OPT/HOMEBREW", count: "1", percent: "33.33" },
        ])
      end

      it "keeps CI and non-CI platform counts separate" do
        command = described_class.new
        allow(command).to receive(:each_influx_record)
          .and_yield({ "os" => "Linux", "arch" => "x86_64", "ci" => "true", "count" => 2 })
          .and_yield({ "os" => "Linux", "arch" => "x86_64", "ci" => "false", "count" => 1 })

        expect(command.query(categories: [:homebrew_os_arch_ci]).fetch(0).fetch(:items)).to eq([
          { number: 1, "os_arch_ci" => "Linux x86_64 (CI)", count: "2", percent: "66.67" },
          { number: 2, "os_arch_ci" => "Linux x86_64", count: "1", percent: "33.33" },
        ])
      end

      it "groups x86-64 CPU families by level and keeps other CPU families" do
        command = described_class.new
        allow(command).to receive(:each_influx_record)
          .and_yield({ "os" => "Linux", "arch" => "x86_64", "cpu_family" => "zen4", "ci" => "true", "count" => 4 })
          .and_yield({ "os" => "Linux", "arch" => "x86_64", "cpu_family" => "skylake", "ci" => "false",
                       "count" => 2 })
          .and_yield({ "os" => "Linux", "arch" => "x86_64", "cpu_family" => "zen3", "ci" => "false", "count" => 1 })
          .and_yield({ "os" => "Linux", "arch" => "arm64", "cpu_family" => "armv8_2_a", "ci" => "false",
                       "count" => 1 })

        expect(command.query(categories: [:homebrew_os_arch_level_ci]).fetch(0).fetch(:items))
          .to eq([
            { number: 1, "os_arch_level_ci" => "Linux x86_64 x86_64-v4 (CI)", count: "4", percent: "50" },
            { number: 2, "os_arch_level_ci" => "Linux x86_64 x86_64-v3", count: "3", percent: "37.50" },
            { number: 3, "os_arch_level_ci" => "Linux arm64 armv8_2_a", count: "1", percent: "12.50" },
          ])
      end

      it "returns an empty CPU level report when no events have a CPU family" do
        command = described_class.new
        allow(command).to receive(:each_influx_record)

        expect(command.query(categories: [:homebrew_os_arch_level_ci]).fetch(0))
          .to include(total_count: 0, total_items: 0, items: [])
      end
    end

    context "with analytics enabled and an InfluxDB token" do
      sig { returns(Utils::Analytics::Influx) }
      subject(:command) { described_class.new }

      before do
        ENV.delete("HOMEBREW_NO_ANALYTICS")
        ENV["HOMEBREW_INFLUXDB_TOKEN"] = "token"

        records = [
          { "env_config" => "HOMEBREW_BAT", "env_config_state" => "non_default", "count" => 2 },
          { "env_config" => "HOMEBREW_BAT", "env_config_state" => "default", "count" => 3 },
          { "env_config" => "HOMEBREW_BAT", "env_config_state" => "unset", "count" => 5 },
          { "env_config" => "HOMEBREW_NO_AUTO_UPDATE", "env_config_state" => "non_default", "count" => 1 },
          { "env_config" => "HOMEBREW_NO_AUTO_UPDATE", "env_config_state" => "unset", "count" => 1 },
          { "env_config" => "HOMEBREW_MAKE_JOBS", "env_config_state" => "default", "count" => 4 },
          { "env_config" => "HOMEBREW_TOTALLY_MADE_UP", "env_config_state" => "non_default", "count" => 100 },
          { "env_config" => "HOMEBREW_BAT", "env_config_state" => "borked", "count" => 50 },
        ]
        allow(command).to receive(:each_influx_record) do |query, &block|
          queries << query
          records.each(&block)
        end
      end

      sig { returns(T::Array[String]) }
      let(:queries) { [] }

      it "ranks sampled environment configurations by non-default use", :aggregate_failures do
        expected = {
          category:    :homebrew_env_config,
          total_items: 3,
          start_date:  Date.today - 30,
          end_date:    Date.today,
          total_count: 16,
          items:       [
            {
              number: 1, env_config: "HOMEBREW_NO_AUTO_UPDATE", count: "2", non_default_count: "1",
              set_default_count: "0", unset_count: "1", percent: "50", default_value: nil
            },
            {
              number: 2, env_config: "HOMEBREW_BAT", count: "10", non_default_count: "2",
              set_default_count: "3", unset_count: "5", percent: "20", default_value: nil
            },
            {
              number: 3, env_config: "HOMEBREW_MAKE_JOBS", count: "4", non_default_count: "0",
              set_default_count: "4", unset_count: "0", percent: "0",
              default_value: "The number of available CPU cores."
            },
          ],
        }
        expect(JSON.pretty_generate(command.query(categories: [:homebrew_env_config]).fetch(0)))
          .to eq(JSON.pretty_generate(expected))
        query = match(/FROM "command_run".*env_config_state IS NOT NULL GROUP BY/)
        expect(queries).to contain_exactly(query.and(include('GROUP BY "env_config","env_config_state"')))
      end
    end
  end

  describe "#query with package renames and tap migrations" do
    sig { returns(Utils::Analytics::Influx) }
    let(:command) { described_class.new }

    before do
      ENV.delete("HOMEBREW_NO_ANALYTICS")
      ENV["HOMEBREW_INFLUXDB_TOKEN"] = "token"
      allow(Tap).to receive(:all).and_return(
        [CoreTap.instance, CoreCaskTap.instance, Tap.fetch("homebrew/old"), Tap.fetch("user/tap")],
      )
      allow(CoreTap.instance).to receive_messages(
        formula_renames: { "old-formula" => "new-formula" },
        cask_renames:    {},
        tap_migrations:  { "moved-formula" => "user/tap/new-formula" },
      )
      allow(CoreCaskTap.instance).to receive_messages(
        formula_renames: {},
        cask_renames:    { "old-cask" => "new-cask" },
        tap_migrations:  { "moved-cask" => "user/tap/new-cask" },
      )
      allow(Tap.fetch("homebrew/old")).to receive_messages(
        formula_renames: {},
        cask_renames:    {},
        tap_migrations:  { "old-formula" => "homebrew/core/old-formula",
                           "old-cask"    => "homebrew/cask" },
      )
      [:formula_renames, :cask_renames, :tap_migrations].each do |method|
        allow(Tap.fetch("user/tap")).to receive(method).and_raise("Unexpected third-party metadata read")
      end

      command
    end

    test_each([
      [:formula_install, :formula, "homebrew/core"],
      [:formula_install_on_request, :formula, "homebrew/core"],
      [:build_error, :formula, "homebrew/core"],
      [:cask_install, :cask, "homebrew/cask"],
    ]) do |(category, dimension, tap_name)|
      context "with renamed #{category} rows" do
        before do
          allow(command).to receive(:each_influx_record)
            .and_yield({ "package" => "old-#{dimension}", "tap_name" => tap_name, "count" => 2 })
            .and_yield({ "package" => "new-#{dimension}", "tap_name" => tap_name, "count" => 3 })
        end

        it "combines renamed #{category} rows and updates totals" do
          expect(command.query(categories: [category]).fetch(0)).to include({
            total_items: 1,
            total_count: 5,
            items:       [{ number: 1, dimension => "new-#{dimension}", count: "5", percent: "100" }],
          })
        end
      end

      context "with migrated #{category} rows" do
        before do
          allow(command).to receive(:each_influx_record)
            .and_yield({ "package" => "moved-#{dimension}", "tap_name" => tap_name, "count" => 2 })
            .and_yield({ "package" => "new-#{dimension}", "tap_name" => "user/tap", "count" => 3 })
        end

        it "combines migrated #{category} rows under their destination tap" do
          expect(command.query(categories: [category]).fetch(0)).to include({
            total_items: 1,
            total_count: 5,
            items:       [{ number: 1, dimension => "user/tap/new-#{dimension}", count: "5", percent: "100" }],
          })
        end
      end

      context "with core and third-party #{category} rows" do
        before do
          allow(command).to receive(:each_influx_record) do |query, &block|
            records = [
              { "package" => "old-#{dimension}", "tap_name" => "homebrew/old", "count" => 2 },
              { "package" => "new-#{dimension}", "tap_name" => tap_name, "count" => 3 },
              { "package" => "moved-#{dimension}", "tap_name" => tap_name, "count" => 7 },
              { "package" => "new-#{dimension}", "tap_name" => "unrelated/tap", "count" => 11 },
            ]
            if query.include?("^homebrew/(core|cask)$")
              records.select! { |record| record["tap_name"] == tap_name }
            end
            records.each(&block)
          end
        end

        it "resolves migrations before filtering #{category} to official packages" do
          expect(command.query(categories: [category], all_core_formulae_json: true).fetch(0)).to include({
            total_items: 1,
            total_count: 5,
            formulae:    { "new-#{dimension}" => [{ dimension => "new-#{dimension}", count: "5" }] },
          })
        end
      end

      context "with unrelated third-party #{category} rows" do
        before do
          allow(command).to receive(:each_influx_record)
            .and_yield({ "package" => "old-#{dimension}", "tap_name" => tap_name, "count" => 5 })
            .and_yield({ "package" => "old-#{dimension}", "tap_name" => "user/tap", "count" => 5 })
            .and_yield({ "package" => "new-#{dimension}", "tap_name" => "user/tap", "count" => 5 })
        end

        it "keeps third-party #{category} names separate without reading their metadata" do
          expect(command.query(categories: [category]).fetch(0).fetch(:items)).to eq([
            { number: 1, dimension => "new-#{dimension}", count: "5", percent: "33.33" },
            { number: 2, dimension => "user/tap/old-#{dimension}", count: "5", percent: "33.33" },
            { number: 3, dimension => "user/tap/new-#{dimension}", count: "5", percent: "33.33" },
          ])
        end
      end
    end

    context "with formula renames" do
      sig { returns(Utils::Analytics::Influx) }
      let(:test_command) { described_class.new }

      it "keeps HEAD counts separate after resolving the names" do
        allow(test_command).to receive(:each_influx_record)
          .and_yield({ "package" => "old-formula", "tap_name" => "homebrew/core", "count" => 2,
                       "options" => "--HEAD --unrelated" })
          .and_yield({ "package" => "new-formula", "tap_name" => "homebrew/core", "count" => 3,
                       "options" => "--HEAD" })
          .and_yield({ "package" => "new-formula", "tap_name" => "homebrew/core", "count" => 7 })

        expect(test_command.query(categories: [:formula_install], all_core_formulae_json: true).fetch(0)).to include(
          total_items: 2,
          total_count: 12,
          formulae:    { "new-formula" => [{ formula: "new-formula", count: "7" },
                                           { formula: "new-formula --HEAD", count: "5" }] },
        )
      end
    end

    it "does not loop on cyclic renames" do
      allow(CoreTap.instance).to receive(:formula_renames).and_return("old-formula" => "old-formula")
      allow(command).to receive(:each_influx_record)
        .and_yield({ "package" => "old-formula", "tap_name" => "homebrew/core", "count" => 2 })

      expect(command.query(categories: [:formula_install]).fetch(0).fetch(:items))
        .to eq([{ number: 1, formula: "old-formula", count: "2", percent: "100" }])
    end
  end

  describe "#test_bot_dimension" do
    it "sorts options and includes the platform and successful result" do
      expect(described_class.new.test_bot_dimension("audit foo --strict --online", os: "macOS", arch: "arm64",
                                                                                passed: true))
        .to eq("audit foo --online --strict (macOS arm64) (PASSED)")
    end

    it "includes failed results" do
      expect(described_class.new.test_bot_dimension("test foo", os: "Linux", arch: "x86_64", passed: false))
        .to eq("test foo (Linux x86_64) (FAILED)")
    end

    it "ignores commands outside the formula test workflow" do
      expect(described_class.new.test_bot_dimension("info foo", os: "Linux", arch: "x86_64", passed: true)).to be_nil
    end

    it "ignores qualified formula names from legacy events" do
      expect(described_class.new.test_bot_dimension("audit user/tap/foo", os: "Linux", arch: "x86_64", passed: true))
        .to be_nil
    end

    it "ignores legacy events containing an empty tap option" do
      expect(described_class.new.test_bot_dimension("install foo --tap=", os: "Linux", arch: "x86_64", passed: true))
        .to be_nil
    end

    it "ignores dependency-only installs" do
      expect(described_class.new.test_bot_dimension("install foo --only-dependencies", os: "Linux", arch: "x86_64",
                                                                                      passed: true)).to be_nil
    end

    it "ignores cached installs" do
      expect(described_class.new.test_bot_dimension("install foo --cached", os: "Linux", arch: "x86_64",
passed: true))
        .to be_nil
    end
  end

  describe "#each_influx_record" do
    it "streams the JSON request to the bridge script and parses JSON lines" do
      command = described_class.new
      bridge = mktmpdir/"fake-python"
      bridge.write "#!/bin/sh\ncat\n"
      bridge.chmod 0755
      allow(command).to receive(:venv_python).and_return(bridge)
      records = []

      command.each_influx_record("SELECT 1") { |record| records << record }

      expect(records).to eq [{
        "host"     => "analytics.brew.sh",
        "database" => Utils::Analytics::INFLUX_BUCKET,
        "query"    => "SELECT 1",
      }]
    end

    it "queries the dev host when HOMEBREW_INFLUXDB_DEV_HOST is set" do
      ENV["HOMEBREW_INFLUXDB_DEV_HOST"] = "1"
      command = described_class.new
      bridge = mktmpdir/"fake-python"
      bridge.write "#!/bin/sh\ncat\n"
      bridge.chmod 0755
      allow(command).to receive(:venv_python).and_return(bridge)
      records = []

      command.each_influx_record("SELECT 1") { |record| records << record }

      expect(records).to contain_exactly(a_hash_including("host" => "dev.analytics.brew.sh"))
    end

    it "reports unauthenticated bridge errors as a token problem" do
      command = described_class.new
      bridge = mktmpdir/"fake-python"
      bridge.write <<~SH
        #!/bin/sh
        cat >/dev/null
        echo "pyarrow.flight.FlightUnauthenticatedError: message: unauthenticated" >&2
        exit 1
      SH
      bridge.chmod 0755
      allow(command).to receive(:venv_python).and_return(bridge)

      expect { command.each_influx_record("SELECT 1") { nil } }
        .to raise_error(SystemExit)
        .and output(/Could not authenticate with InfluxDB/).to_stderr
    end

    it "reports other bridge failures with their standard error output" do
      command = described_class.new
      bridge = mktmpdir/"fake-python"
      bridge.write <<~SH
        #!/bin/sh
        cat >/dev/null
        echo "Traceback: boom" >&2
        exit 1
      SH
      bridge.chmod 0755
      allow(command).to receive(:venv_python).and_return(bridge)

      expect { command.each_influx_record("SELECT 1") { nil } }
        .to raise_error(SystemExit)
        .and output(/InfluxDB query failed:\nTraceback: boom/).to_stderr
    end
  end
end
