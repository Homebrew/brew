# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/formula-analytics"

RSpec.describe Homebrew::DevCmd::FormulaAnalytics do
  it_behaves_like "parseable arguments"

  describe "#run" do
    sig { returns(RSpec::Mocks::InstanceVerifyingDouble) }
    let(:influx) do
      instance_double(Utils::Analytics::Influx, setup_python: nil, venv_python: Pathname("python"),
                      influxdb_query_script: Pathname("query.py"), query: [])
    end

    before { allow(Utils::Analytics::Influx).to receive(:new).and_return(influx) }

    it "checks the Python environment without running a query when setting up", :aggregate_failures do
      expect(SystemCommand).to receive(:safe_system).with(Pathname("python"), Pathname("query.py"), "--check")
      expect(influx).not_to receive(:query)

      described_class.new(["--setup"]).run
    end

    it "prints each result as JSON for the requested period" do
      allow(influx).to receive(:query).with(categories: [], days_ago: 7, all_core_formulae_json: true)
                                      .and_return([{ total_count: 42 }, { total_count: 7 }])

      expect { described_class.new(["--days-ago=7", "--all-core-formulae-json"]).run }
        .to output(%Q({\n  "total_count": 42\n}\n{\n  "total_count": 7\n}\n)).to_stdout
    end

    test_each_hash({
      "--build-error"                  => :build_error,
      "--cask-install"                 => :cask_install,
      "--install"                      => :formula_install,
      "--install-on-request"           => :formula_install_on_request,
      "--homebrew-devcmdrun-developer" => :homebrew_devcmdrun_developer,
      "--homebrew-env-config"          => :homebrew_env_config,
      "--homebrew-os-arch-ci"          => :homebrew_os_arch_ci,
      "--homebrew-os-arch-level-ci"    => :homebrew_os_arch_level_ci,
      "--homebrew-prefixes"            => :homebrew_prefixes,
      "--homebrew-versions"            => :homebrew_versions,
      "--os-version"                   => :os_versions,
      "--brew-command-run"             => :command_run,
      "--brew-command-run-options"     => :command_run_options,
      "--brew-test-bot-test"           => :test_bot_test,
    }) do |flag, category|
      it "queries the last 30 days of the #{category} category for #{flag}" do
        expect(influx).to receive(:query).with(categories: [category], days_ago: 30, all_core_formulae_json: false)
                                         .and_return([])

        described_class.new([flag]).run
      end
    end
  end
end
