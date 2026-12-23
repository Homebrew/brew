# typed: true
# frozen_string_literal: true

require "cask/cask_loader"
require "cask/ci/runner_matrix"

RSpec.describe Cask::CI::RunnerMatrix do
  def c_on_macos_depends_on_intel
    Cask::Cask.new("test-on-macos-depends-on-intel") do
      os macos: "darwin", linux: "linux"

      version "0.0.1,2"

      url "https://brew.sh/test-0.0.1.dmg"
      name "Test"
      desc "Test cask"
      homepage "https://brew.sh"

      on_macos do
        depends_on arch: :x86_64
      end
    end
  end

  def macos_cask(name, minimum: nil, maximum: nil)
    Cask::Cask.new(name) do
      version "0.0.1,2"
      url "https://brew.sh/test-0.0.1.dmg"
      name "Test"
      desc "Test cask"
      homepage "https://brew.sh"

      depends_on macos: minimum if minimum
      depends_on maximum_macos: maximum if maximum

      app "Test.app"
    end
  end

  let(:c_maximum_macos) { macos_cask("test-maximum-macos", maximum: :sequoia) }

  def c
    Cask::Cask.new("test-font") do
      version "0.0.1,2"

      url "https://brew.sh/test-0.0.1.dmg"
      name "Test"
      desc "Test cask"
      homepage "https://brew.sh"

      font "Test.ttf"
    end
  end

  describe "cask job audit arguments" do
    subject(:jobs) do
      described_class.generate(CoreCaskTap.instance, ["test"], added_casks: [], labels:, skip_install: false,
                               new_cask: false)
    end

    let(:c_macos_version_variations) do
      Cask::Cask.new("test-macos-version-variations") do
        on_sequoia :or_older do
          version "0.0.1"
        end
        on_tahoe :or_newer do
          version "0.0.2"
        end

        url "https://brew.sh/test.dmg"
        name "Test"
        desc "Test cask"
        homepage "https://brew.sh"

        depends_on :macos

        app "Test.app"
      end
    end
    let(:labels) { [] }
    let(:cask) { c_macos_version_variations }

    let(:audit_args_by_runner) { jobs.to_h { |job| [job.fetch(:runner), job.fetch(:audit_args)] } }

    before do
      allow(Cask::CaskLoader).to receive(:from_tap_path).and_return(cask)
    end

    context "when a cask varies across macOS versions" do
      it "skips the signing audit only on macOS 15" do
        expect(audit_args_by_runner).to eq(
          "macos-15" => ["--online", "--except", "signing"],
          "macos-26" => ["--online"],
          "xcode-27" => ["--online"],
        )
      end
    end

    context "with a macOS variant and labels skipping install, livecheck and homepage audits" do
      let(:labels) { %w[ci-skip-install ci-skip-homepage ci-skip-livecheck] }

      def homepage = "homepage_https_availability,homepage_domain_age"

      it "merges the label's exceptions on every runner", :aggregate_failures do
        exceptions = "#{homepage},#{Cask::CI::RunnerMatrix::LIVECHECK_AUDITS.join(",")}"
        expect(audit_args_by_runner).to eq(
          "macos-15" => ["--online", "--except", "#{exceptions},signing"],
          "macos-26" => ["--online", "--except", exceptions],
          "xcode-27" => ["--online", "--except", exceptions],
        )
        sequoia = jobs.find { |row| row.fetch(:runner) == "macos-15" } || raise("missing macos-15 runner")
        expect(sequoia.fetch(:test_bot_args))
          .to contain_exactly("--only-casks", "--skip-install", "--skip-livecheck", "--except=#{homepage},signing")
      end
    end

    context "with bare added tokens" do
      subject(:test_jobs) do
        described_class.generate(CoreCaskTap.instance, %w[test other/tap/test another/tap/test],
                                 added_casks: %w[test another/tap/test], labels: [], skip_install: false,
                                 new_cask: false)
      end

      it "scopes them to the default tap", :aggregate_failures do
        expect(test_jobs.to_h { |job| [job.fetch(:tap), Array(job.fetch(:audit_args)).include?("--new")] })
          .to eq("homebrew/cask" => true, "other/tap" => false, "another/tap" => true)
        expect(test_jobs.map { |job| job.values_at(:testing_casks, :added_casks) }.uniq)
          .to eq([%w[test test], ["other/tap/test", ""], %w[another/tap/test another/tap/test]])
      end
    end

    it "passes added casks to test-bot so it audits them as new" do
      jobs = described_class.generate(CoreCaskTap.instance, %w[test other/tap/test], added_casks: %w[test],
                                      labels: [], skip_install: false, new_cask: false)

      expect(jobs.to_h { |job| [job.fetch(:tap), Array(job.fetch(:test_bot_args)).grep(/\A--added-casks=/)] })
        .to eq("homebrew/cask" => ["--added-casks=test"], "other/tap" => [])
    end

    it "escapes the path of a cask without runners in annotations" do
      allow(Cask::CaskLoader).to receive(:from_tap_path).and_return(macos_cask("test", maximum: :ventura))

      expect do
        described_class.generate(CoreCaskTap.instance, ["test,other"], added_casks: [], labels: [],
                                 skip_install: false, new_cask: false)
      end.to output(%r{^::warning file=Casks/test%2Cother\.rb::No CI runner}).to_stdout
    end

    context "when only macOS 15 downloads a cask's URL" do
      let(:cask) do
        Cask::Cask.new("test-sequoia-only-url") do
          on_sequoia :or_older do
            version "0.0.1"
          end
          on_tahoe :or_newer do
            version "0.0.2"
          end

          url "https://brew.sh/test-#{version}.dmg"
          name "Test"
          desc "Test cask"
          homepage "https://brew.sh"

          depends_on :macos

          app "Test.app"
        end
      end

      it "keeps the signing audit" do
        expect(audit_args_by_runner).to eq(
          "macos-15" => ["--online"],
          "macos-26" => ["--online"],
          "xcode-27" => ["--online"],
        )
      end
    end

    context "when macOS 15 is the only macOS runner for a cask" do
      let(:cask) { c_maximum_macos }

      it "keeps the signing audit" do
        expect(audit_args_by_runner).to eq("macos-15" => ["--online"])
      end
    end
  end

  describe "::filter_runners" do
    let(:arm_linux_runner) { OS::LINUX_CI_ARM_RUNNER }

    context "when cask does not have on_system blocks/calls or `depends_on arch`" do
      let!(:c_app_only_macos) do
        Cask::Cask.new("test-on-macos-guarded-stanza") do
          os macos: "darwin", linux: "linux"
          version "0.0.1,2"

          url "https://brew.sh/test-0.0.1.dmg"
          name "Test"
          desc "Test cask"
          homepage "https://brew.sh"

          on_macos { app "Test.app" }
        end
      end

      it "returns an array including everything", :aggregate_failures do
        expect(described_class.filter_runners(c))
          .to eq({
            { arch: :arm, name: "macos-15", symbol: :sequoia }      => 0.0,
            { arch: :arm, name: "macos-26", symbol: :tahoe }        => 0.0,
            { arch: :arm, name: "xcode-27", symbol: :golden_gate }  => 1.0,
            { arch: :arm, name: arm_linux_runner, symbol: :linux }  => 1.0,
            { arch: :intel, name: "ubuntu-latest", symbol: :linux } => 1.0,
          })

        expect(described_class.filter_runners(c_app_only_macos))
          .to eq({
            { arch: :arm, name: "macos-15", symbol: :sequoia }      => 0.0,
            { arch: :arm, name: "macos-26", symbol: :tahoe }        => 0.0,
            { arch: :arm, name: "xcode-27", symbol: :golden_gate }  => 1.0,
            { arch: :arm, name: arm_linux_runner, symbol: :linux }  => 1.0,
            { arch: :intel, name: "ubuntu-latest", symbol: :linux } => 1.0,
          })
      end
    end

    context "when cask is disabled" do
      let(:c_disabled_on_macos) do
        Cask::Cask.new("test-disabled-on-macos") do
          os macos: "darwin", linux: "linux"
          version "0.0.1,2"

          url "https://brew.sh/test-0.0.1.dmg"
          name "Test"
          desc "Test cask"
          homepage "https://brew.sh"

          on_macos { disable! date: "2020-01-01", because: :fails_gatekeeper_check }
        end
      end

      let(:c_disabled) do
        Cask::Cask.new("test-disabled") do
          version "0.0.1,2"

          url "https://brew.sh/test-0.0.1.dmg"
          name "Test"
          desc "Test cask"
          homepage "https://brew.sh"

          disable! date: "2020-01-01", because: :discontinued
        end
      end

      it "excludes the runners the cask is disabled on" do
        expect(described_class.filter_runners(c_disabled_on_macos))
          .to eq({
            { arch: :arm, name: arm_linux_runner, symbol: :linux }  => 1.0,
            { arch: :intel, name: "ubuntu-latest", symbol: :linux } => 1.0,
          })
      end

      it "excludes every runner for a cask disabled everywhere" do
        expect(described_class.filter_runners(c_disabled)).to eq({})
      end
    end

    context "when cask does not have on_system blocks/calls but has macOS specific stanza" do
      let(:c_app) do
        Cask::Cask.new("test-app") do
          version "0.0.1,2"

          url "https://brew.sh/test-0.0.1.dmg"
          name "Test"
          desc "Test cask"
          homepage "https://brew.sh"

          depends_on :macos

          app "Test.app"
        end
      end

      it "returns an array including all macOS" do
        expect(described_class.filter_runners(c_app))
          .to eq({
            { arch: :arm, name: "macos-15", symbol: :sequoia }     => 0.0,
            { arch: :arm, name: "macos-26", symbol: :tahoe }       => 0.0,
            { arch: :arm, name: "xcode-27", symbol: :golden_gate } => 1.0,
          })
      end
    end

    context "when cask has a macOS version requirement" do
      it "filters by the minimum macOS version" do
        c_minimum_macos = macos_cask("test-minimum-macos", minimum: :tahoe)
        expect(described_class.filter_runners(c_minimum_macos))
          .to eq({
            { arch: :arm, name: "macos-26", symbol: :tahoe }       => 0.0,
            { arch: :arm, name: "xcode-27", symbol: :golden_gate } => 1.0,
          })
      end

      it "filters by the maximum macOS version" do
        expect(described_class.filter_runners(c_maximum_macos))
          .to eq({ { arch: :arm, name: "macos-15", symbol: :sequoia } => 0.0 })
      end

      it "filters by both macOS version bounds" do
        c_minimum_and_maximum_macos = macos_cask("test-minimum-and-maximum-macos", minimum: :sequoia, maximum: :tahoe)
        expect(described_class.filter_runners(c_minimum_and_maximum_macos))
          .to eq({
            { arch: :arm, name: "macos-15", symbol: :sequoia } => 0.0,
            { arch: :arm, name: "macos-26", symbol: :tahoe }   => 0.0,
          })
      end

      it "returns no runners below the supported macOS versions" do
        c_maximum_macos_below_all_runners = macos_cask("test-maximum-macos-below-all-runners", maximum: :ventura)
        # A requirement excluding all runners must skip macOS, not test them all.
        expect(described_class.filter_runners(c_maximum_macos_below_all_runners)).to eq({})
      end
    end

    context "when cask only supports Linux" do
      let(:c_linux) do
        Cask::Cask.new("test-linux") do
          version "0.0.1,2"

          url "https://brew.sh/test-0.0.1.tar.gz"
          name "Test"
          desc "Test cask"
          homepage "https://brew.sh"

          depends_on :linux

          binary "test"
        end
      end

      it "returns an array including all Linux" do
        expect(described_class.filter_runners(c_linux))
          .to eq({
            { arch: :arm, name: arm_linux_runner, symbol: :linux }  => 1.0,
            { arch: :intel, name: "ubuntu-latest", symbol: :linux } => 1.0,
          })
      end
    end

    context "when cask does not have on_system blocks/calls but has `depends_on arch`" do
      let(:c_depends_macos_on_intel) do
        Cask::Cask.new("test-depends-on-intel") do
          version "0.0.1,2"

          url "https://brew.sh/test-0.0.1.dmg"
          name "Test"
          desc "Test cask"
          homepage "https://brew.sh"

          depends_on :macos
          depends_on arch: :x86_64

          app "Test.app"
        end
      end

      it "returns no runners for an Intel-only macOS cask" do
        expect(described_class.filter_runners(c_depends_macos_on_intel)).to eq({})
      end
    end

    context "when cask has on_system blocks/calls but does not have `depends_on arch`" do
      let(:c_on_system) do
        Cask::Cask.new("test-on-system") do
          os macos: "darwin", linux: "linux"

          version "0.0.1,2"

          url "https://brew.sh/test-0.0.1.dmg"
          name "Test"
          desc "Test cask"
          homepage "https://brew.sh"
        end
      end

      it "returns an array with combinations of OS and architectures" do
        expect(described_class.filter_runners(c_on_system))
          .to eq({
            { arch: :arm, name: "macos-15", symbol: :sequoia }      => 0.0,
            { arch: :arm, name: "macos-26", symbol: :tahoe }        => 0.0,
            { arch: :arm, name: "xcode-27", symbol: :golden_gate }  => 1.0,
            { arch: :arm, name: arm_linux_runner, symbol: :linux }  => 1.0,
            { arch: :intel, name: "ubuntu-latest", symbol: :linux } => 1.0,
          })
      end
    end

    shared_context "when cask has on_system blocks/calls and `depends_on arch`" do
      let(:c_on_system_depends_on_mixed) do
        Cask::Cask.new("test-on-system-depends-on-mixed") do
          os macos: "darwin", linux: "linux"

          version "0.0.1,2"

          url "https://brew.sh/test-0.0.1.dmg"
          name "Test"
          desc "Test cask"
          homepage "https://brew.sh"

          on_macos do
            depends_on arch: :x86_64
          end

          on_linux do
            depends_on arch: :arm64
          end
        end
      end
    end

    context "when cask has on_system blocks/calls and `depends_on arch`" do
      include_context "when cask has on_system blocks/calls and `depends_on arch`"

      it "skips macOS runners for an Intel dependency on macOS" do
        expect(described_class.filter_runners(c_on_macos_depends_on_intel))
          .to eq({
            { arch: :intel, name: "ubuntu-latest", symbol: :linux } => 1.0,
            { arch: :arm, name: arm_linux_runner, symbol: :linux }  => 1.0,
          })
      end

      it "runs on ARM Linux when macOS requires Intel and Linux requires ARM" do
        expect(described_class.filter_runners(c_on_system_depends_on_mixed))
          .to eq({ { arch: :arm, name: arm_linux_runner, symbol: :linux } => 1.0 })
      end
    end

    context "when cask has on_system blocks/calls and `depends_on arch` with an Intel-only cask" do
      include_context "when cask has on_system blocks/calls and `depends_on arch`"

      let(:cask) do
        Cask::Cask.new("test-on-system-depends-on-intel") do
          os macos: "darwin", linux: "linux"

          version "0.0.1,2"

          url "https://brew.sh/test-0.0.1.dmg"
          name "Test"
          desc "Test cask"
          homepage "https://brew.sh"

          depends_on arch: :x86_64
        end
      end

      it "runs the cask on Intel Linux" do
        expect(described_class.filter_runners(cask))
          .to eq({ { arch: :intel, name: "ubuntu-latest", symbol: :linux } => 1.0 })
      end
    end

    context "when cask has on_system blocks/calls and `depends_on arch` with an Intel dependency on Linux" do
      include_context "when cask has on_system blocks/calls and `depends_on arch`"

      let(:cask) do
        Cask::Cask.new("test-on-linux-depends-on-intel") do
          os macos: "darwin", linux: "linux"

          version "0.0.1,2"

          url "https://brew.sh/test-0.0.1.dmg"
          name "Test"
          desc "Test cask"
          homepage "https://brew.sh"

          on_linux { depends_on arch: :x86_64 }
        end
      end

      it "restricts only Linux runners" do
        expect(described_class.filter_runners(cask))
          .to eq({
            { arch: :arm, name: "macos-15", symbol: :sequoia }      => 0.0,
            { arch: :arm, name: "macos-26", symbol: :tahoe }        => 0.0,
            { arch: :arm, name: "xcode-27", symbol: :golden_gate }  => 1.0,
            { arch: :intel, name: "ubuntu-latest", symbol: :linux } => 1.0,
          })
      end
    end

    context "when cask has on_system blocks/calls and `depends_on arch` with an ARM dependency on macOS" do
      include_context "when cask has on_system blocks/calls and `depends_on arch`"

      let(:cask) do
        Cask::Cask.new("test-on-macos-depends-on-arm") do
          os macos: "darwin", linux: "linux"

          version "0.0.1,2"

          url "https://brew.sh/test-0.0.1.dmg"
          name "Test"
          desc "Test cask"
          homepage "https://brew.sh"

          on_macos { depends_on arch: :arm64 }
        end
      end

      it "keeps all runners" do
        expect(described_class.filter_runners(cask))
          .to eq({
            { arch: :arm, name: "macos-15", symbol: :sequoia }      => 0.0,
            { arch: :arm, name: "macos-26", symbol: :tahoe }        => 0.0,
            { arch: :arm, name: "xcode-27", symbol: :golden_gate }  => 1.0,
            { arch: :arm, name: arm_linux_runner, symbol: :linux }  => 1.0,
            { arch: :intel, name: "ubuntu-latest", symbol: :linux } => 1.0,
          })
      end
    end
  end

  describe "::runners" do
    let(:arm_linux_runner) { OS::LINUX_CI_ARM_RUNNER }

    it "selects one macOS runner and every Linux runner" do
      allow(described_class).to receive(:random_runner) { |runners| runners.keys.first }

      expect(described_class.runners(cask: c).map { |runner| runner.fetch(:name) })
        .to contain_exactly("macos-15", arm_linux_runner, "ubuntu-latest")
    end

    it "selects only Linux runners for an Intel-only macOS cask" do
      expect(described_class.runners(cask: c_on_macos_depends_on_intel).map { |runner| runner.fetch(:name) })
        .to contain_exactly(arm_linux_runner, "ubuntu-latest")
    end
  end
end
