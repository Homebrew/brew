# typed: true
# frozen_string_literal: true

require "exceptions"

RSpec.describe "Exception" do
  describe MultipleVersionsInstalledError do
    subject(:error) do
      described_class.new <<~EOS
        foo has multiple installed versions
        Run `brew uninstall --force foo` to remove all versions.
      EOS
    end

    it(:to_s) do
      expect(error.to_s).to eq <<~EOS
        foo has multiple installed versions
        Run `brew uninstall --force foo` to remove all versions.
      EOS
    end
  end

  describe NoSuchKegError do
    context "without a tap" do
      subject(:error) { described_class.new("foo") }

      it(:to_s) { expect(error.to_s).to eq("No such keg: #{HOMEBREW_CELLAR}/foo") }
    end

    context "with a tap" do
      subject(:error) { described_class.new("foo", tap:) }

      let(:tap) { instance_double(Tap, to_s: "u/r") }

      it(:to_s) { expect(error.to_s).to eq("No such keg: #{HOMEBREW_CELLAR}/foo from tap u/r") }
    end
  end

  describe FormulaValidationError do
    subject(:error) { described_class.new("foo", "sha257", "magic") }

    it(:to_s) do
      expect(error.to_s).to eq(%q(invalid attribute for formula 'foo': sha257 ("magic")))
    end
  end

  describe FormulaOrCaskUnspecifiedError do
    it(:to_s) do
      expect(described_class.new.to_s).to eq("Invalid usage: this command requires a formula or cask argument")
    end
  end

  describe KegUnspecifiedError do
    it(:to_s) { expect(described_class.new.to_s).to eq("Invalid usage: this command requires a keg argument") }
  end

  describe FormulaOrCaskUnavailableError do
    it "asks for a core tap clone when the API was disabled automatically and the tap is missing" do
      allow(Homebrew::EnvConfig).to receive(:automatically_set_no_install_from_api?).and_return(true)
      allow(CoreTap.instance).to receive(:installed?).and_return(false)

      expect(described_class.new("foo").to_s)
        .to end_with("\nA full git tap clone is required to use this command on core packages.")
    end
  end

  describe TapFormulaOrCaskUnavailableError do
    subject(:error) { described_class.new(tap, "foo") }

    let(:tap) { Tap.fetch("u", "r") }

    it(:to_s) {
      expect(error.to_s).to match(%r{If you trust this tap, tap it explicitly and then try again:\n  brew tap u/r})
    }
  end

  describe FormulaUnavailableError do
    subject(:error) { described_class.new("foo") }

    describe "#dependent_s" do
      it "returns nil if there is no dependent" do
        expect(error.dependent_s).to be_nil
      end

      it "returns nil if it depended on by itself" do
        error.dependent = "foo"
        expect(error.dependent_s).to be_nil
      end

      it "returns a string if there is a dependent" do
        error.dependent = "foobar"
        expect(error.dependent_s).to eq(" (dependency of foobar)")
      end
    end

    describe "#did_you_mean" do
      it "suggests a similar formula name once when several taps have it" do
        allow(Formula).to receive(:full_names).and_return(%w[foo/bar/twin foo/baz/twin])

        expect(described_class.new("twim").did_you_mean).to eq("Did you mean twin?")
      end
    end

    context "without a dependent" do
      it(:to_s) { expect(error.to_s).to match(/^No available formula with the name "foo"\./) }
    end

    context "with a dependent" do
      before do
        error.dependent = "foobar"
      end

      it(:to_s) do
        expect(error.to_s).to match(/^No available formula with the name "foo" \(dependency of foobar\)\./)
      end
    end
  end

  describe TapFormulaUnavailableError do
    subject(:error) { described_class.new(tap, "foo") }

    let(:tap) { Tap.fetch("u", "r") }

    it(:to_s) {
      expect(error.to_s).to match(%r{If you trust this tap, tap it explicitly and then try again:\n  brew tap u/r})
    }

    it "suggests `--force` for homebrew/core" do
      allow(CoreTap.instance).to receive(:installed?).and_return(false)

      expect(described_class.new(CoreTap.instance, "foo").to_s).to end_with("\n  brew tap --force homebrew/core")
    end
  end

  describe FormulaClassUnavailableError do
    subject(:error) { described_class.new("foo", "foo.rb", "Foo", list) }

    let(:mod) do
      mod = Module.new
      mod.const_set :Bar, Class.new(Requirement)
      mod.const_set :Baz, Class.new(Formula)
      mod
    end

    let(:list) { [] }

    context "when there are no classes" do
      it(:to_s) do
        expect(error.to_s).to include("Expected to find class Foo, but found no classes.")
      end
    end

    context "when the class is not derived from Formula" do
      # The constant lives on the dynamically built test module.
      # rubocop:disable Sorbet/ConstantsFromStrings
      let(:list) { [mod.const_get(:Bar)] }
      # rubocop:enable Sorbet/ConstantsFromStrings

      it(:to_s) do
        expect(error.to_s).to include("Expected to find class Foo, but only found: Bar (not derived from Formula!).")
      end
    end

    context "when the class is derived from Formula" do
      # The constant lives on the dynamically built test module.
      # rubocop:disable Sorbet/ConstantsFromStrings
      let(:list) { [mod.const_get(:Baz)] }
      # rubocop:enable Sorbet/ConstantsFromStrings

      it(:to_s) { expect(error.to_s).to include("Expected to find class Foo, but only found: Baz.") }
    end
  end

  describe FormulaUnreadableError do
    subject(:error) { described_class.new("foo", formula_error) }

    let(:formula_error) { LoadError.new("bar") }

    it(:to_s) { expect(error.to_s).to eq("foo: bar") }
  end

  describe TapUnavailableError do
    subject(:error) { described_class.new("foo") }

    it(:to_s) { expect(error.to_s).to eq("No available tap foo.\nRun brew tap-new foo to create a new foo tap!\n") }

    it "suggests forcing an official tap that is not tapped" do
      expect(described_class.new("homebrew/core").to_s)
        .to eq("No available tap homebrew/core.\nRun brew tap --force homebrew/core to tap homebrew/core!\n")
    end
  end

  describe TapAlreadyTappedError do
    subject(:error) { described_class.new("foo") }

    it(:to_s) { expect(error.to_s).to eq("Tap foo already tapped.\n") }
  end

  describe BuildError do
    subject(:error) { described_class.new(formula, "badprg", ["arg1", 2, Pathname.new("arg3"), :arg4], {}) }

    let(:formula) { instance_double(Formula, name: "foo") }

    it(:to_s) { expect(error.to_s).to eq("Failed executing: badprg arg1 2 arg3 arg4") }

    describe "#issues" do
      let(:formula) { instance_double(Formula, name: "foo", tap: nil) }
      let(:issue) { { "title" => "foo fails to build", "html_url" => "https://example.com/1" } }

      before { ENV.delete("HOMEBREW_NO_BUILD_ERROR_ISSUES") }

      it "returns the open issues for the formula" do
        allow(GitHub).to receive(:issues_for_formula).with("foo", tap: nil, state: "open", type: "issue")
                                                     .and_return([issue])

        expect(error.issues).to eq([issue])
      end

      it "warns and returns no issues when GitHub cannot be queried", :aggregate_failures do
        allow(GitHub).to receive(:issues_for_formula).and_raise(GitHub::API::Error, "rate limited")

        expect { error.issues }
          .to output(/Unable to query GitHub for recent issues on the tap\nrate limited/).to_stderr
        expect(error.issues).to eq([])
      end

      it "does not query GitHub when issue lookup is disabled", :aggregate_failures do
        ENV["HOMEBREW_NO_BUILD_ERROR_ISSUES"] = "1"

        expect(GitHub).not_to receive(:issues_for_formula)
        expect(error.issues).to eq([])
      end

      it "has no issues without a formula" do
        expect(described_class.new(nil, "badprg", [], {}).issues).to eq([])
      end
    end

    context "when dumped verbosely" do
      let(:logs) { mktmpdir }
      let(:formula) do
        instance_double(Formula, name: "foo", full_name: "foo", version: "1.0", tap?: false, tap: nil,
                                 path: Pathname("/foo.rb"), logs:, head?: false, deprecated?: false, disabled?: false)
      end

      before do
        require "diagnostic"
        require "system_config"
        ENV["HOMEBREW_NO_BUILD_ERROR_ISSUES"] = "1"
        allow(SystemConfig).to receive(:dump_verbose_config)
        allow(Homebrew::Diagnostic::Checks).to receive(:new)
          .and_return(instance_double(Homebrew::Diagnostic::Checks, build_error_checks: []))
        (logs/"01.make").write("")
      end

      it "prints the formula, environment and logs" do
        expect { error.dump(verbose: true) }
          .to output(%r{==> Formula\nPath: /foo\.rb\n==> Configuration\n==> ENV\n.*Logs:\n     #{logs}/01\.make\n}m)
          .to_stdout
          .and output(/Error: foo 1\.0 did not build/).to_stderr
      end
    end

    context "with a third-party tap that has an issues URL" do
      let(:tap) { Tap.fetch("example", "tools") }

      let(:stable) do
        instance_double(Formula, name: "stable", head?: false, deprecated?: false, disabled?: false, tap:)
      end

      let(:stable_error) { described_class.new(stable, "make", [], {}) }

      before do
        require "diagnostic"
        allow(tap).to receive(:issues_url).and_return("https://example.com/issues")

        stable

        allow(formula).to receive(:head?).and_return(true)

        stable_error.build_flags = %w[--build-bottle --build-from-source HOMEBREW_DEVELOPER=1]
        allow(stable_error).to receive(:issues).and_return([{ "title"    => "Build fix",
                                                              "html_url" => "https://example.com/1" }])
        allow(Homebrew::Diagnostic).to receive(:support_tiers).and_return([])
        allow(Homebrew::Diagnostic::Checks).to receive(:new)
          .and_return(instance_double(Homebrew::Diagnostic::Checks, build_error_checks: []))
        allow(OS).to receive(:third_party_homebrew).and_return(nil)
        stub_const("OS::ISSUES_URL", "https://docs.brew.sh/Troubleshooting")
      end

      it "reports each failed formula separately and keeps the worst tier for the exit summary",
         :aggregate_failures do
        expect { error.dump }.to output(/Homebrew Discussions/).to_stdout
        expect { stable_error.dump }.to output(%r{https://example.com/issues.*Build fix}m).to_stdout
        expect(Utils::Output.issue_reporting_message(formula: stable)).to be_nil
        expect { Homebrew::Diagnostic.report_support_tier }.to output(/Tier 3/).to_stderr
      end
    end
  end

  describe OperationInProgressError do
    subject(:error) { described_class.new(Pathname("foo")) }

    it(:to_s) { expect(error.to_s).to include("has already locked foo") }

    it "includes the lock context from the environment" do
      ENV["HOMEBREW_LOCK_CONTEXT"] = "Locked by a test."

      expect(error.to_s).to include("has already locked foo.\nLocked by a test.\n")
    end
  end

  describe UnsatisfiedRequirements do
    it "describes a single unsatisfied requirement" do
      expect(described_class.new([instance_double(Requirement)]).to_s)
        .to eq("An unsatisfied requirement failed this build.")
    end
  end

  describe FormulaUnknownPythonError do
    subject(:error) { described_class.new(instance_double(Formula, full_name: "foo/bar")) }

    it(:to_s) { expect(error.to_s).to include("in the `foo/bar` formula\ncannot be guessed automatically because") }
  end

  describe FormulaAmbiguousPythonError do
    subject(:error) { described_class.new(instance_double(Formula, full_name: "foo/bar")) }

    it(:to_s) { expect(error.to_s).to include("in the `foo/bar` formula\ncannot be guessed automatically.\n") }
  end

  describe UnbottledError do
    subject(:error) { described_class.new([instance_double(Formula, to_s: "foo")]) }

    it(:to_s) do
      expect(error.to_s).to start_with(<<~EOS)
        The following formula cannot be installed from bottle and must be
        built from source.
          foo
      EOS
    end
  end

  describe FormulaInstallationAlreadyAttemptedError do
    subject(:error) { described_class.new(formula) }

    let(:formula) { instance_double(Formula, full_name: "foo/bar") }

    it(:to_s) { expect(error.to_s).to eq("Formula installation already attempted: foo/bar") }
  end

  describe FormulaConflictError do
    subject(:error) { described_class.new(formula, [conflict]) }

    let(:formula) { instance_double(Formula, full_name: "foo/qux") }
    let(:conflict) { instance_double(Formula::FormulaConflict, name: "bar", reason: "I decided to") }

    it(:to_s) { expect(error.to_s).to include("brew unlink bar") }
  end

  describe CompilerSelectionError do
    subject(:error) { described_class.new(formula) }

    let(:formula) { instance_double(Formula, full_name: "foo") }

    it(:to_s) { expect(error.to_s).to include("foo cannot be built with any available compilers.") }
  end

  describe CurlDownloadStrategyError do
    context "when the file does not exist" do
      subject(:error) { described_class.new("file:///tmp/foo") }

      it(:to_s) { expect(error.to_s).to eq("File cannot be read: /tmp/foo") }
    end

    context "when the download failed" do
      subject(:error) { described_class.new("https://brew.sh") }

      it(:to_s) { expect(error.to_s).to eq("Download failed: https://brew.sh") }
    end
  end

  describe HomebrewCurlDownloadStrategyError do
    subject(:error) { described_class.new("https://brew.sh") }

    it(:to_s) do
      expect(error.to_s).to eq("Download failed: Homebrew-installed `curl` is not installed for: https://brew.sh")
    end
  end

  describe ErrorDuringExecution do
    subject(:error) { described_class.new(["badprg", "arg1", "arg2"], status:) }

    let(:status) { instance_double(Process::Status, exitstatus: 17, termsig: nil) }

    it(:to_s) { expect(error.to_s).to eq("Failure while executing; `badprg arg1 arg2` exited with 17.") }

    it "redacts secrets in array and hash arguments" do
      cmd = ["curl", ["--user", "secret"], { "TOKEN" => "secret", "UNSET" => nil }]

      expect(described_class.new(cmd, status:, secrets: ["secret"]).cmd)
        .to eq(["curl", ["--user", "******"], { "TOKEN" => "******", "UNSET" => nil }])
    end

    it "requires a status with an exit status or a terminating signal" do
      expect { described_class.new(["badprg"], status: {}) }
        .to raise_error(ArgumentError, "Status neither has `exitstatus` nor `termsig`.")
    end
  end

  describe ChecksumMismatchError do
    subject(:error) { described_class.new("/file.tar.gz", expected_checksum, actual_checksum) }

    let(:expected_checksum) { instance_double(Checksum, to_s: "deadbeef") }
    let(:actual_checksum) { instance_double(Checksum, to_s: "deadcafe") }

    it(:to_s) { expect(error.to_s).to include("SHA-256 mismatch") }
    it(:actual) { expect(error.actual).to eq(actual_checksum) }

    it "does not add an HTML hint for non-HTML downloads" do
      Tempfile.create("brew-checksum-test") do |file|
        file.binmode
        file.write("PK\x03\x04binary-content")
        file.flush
        message = described_class.new(Pathname(file.path), expected_checksum, actual_checksum).to_s
        expect(message).not_to include("HTML/XML")
      end
    end

    it "adds an HTML hint when the download is an HTML page" do
      Tempfile.create("brew-checksum-test") do |file|
        file.binmode
        file.write('<!doctype html><html lang="en"><head><title>Oh noes!</title>')
        file.flush
        message = described_class.new(Pathname(file.path), expected_checksum, actual_checksum).to_s
        expect(message).to include("HTML/XML, not a binary")
      end
    end

    it "suggests removing a cached HTML download by its path within the cache" do
      download = HOMEBREW_CACHE/"downloads/page.tar.gz"
      download.dirname.mkpath
      download.write("<html>")

      expect(described_class.new(download, expected_checksum, actual_checksum).to_s)
        .to include('rm "$(brew --cache)/downloads/page.tar.gz"')
    end
  end

  describe ResourceMissingError do
    subject(:error) { described_class.new(formula, resource) }

    let(:formula) { instance_double(Formula, full_name: "bar") }
    let(:resource) { instance_double(Resource, inspect: "<resource foo>") }

    it(:to_s) { expect(error.to_s).to eq("bar does not define resource <resource foo>") }
  end

  describe DuplicateResourceError do
    subject(:error) { described_class.new(resource) }

    let(:resource) { instance_double(Resource, inspect: "<resource foo>") }

    it(:to_s) { expect(error.to_s).to eq("Resource <resource foo> is defined more than once") }
  end

  describe BottleFormulaUnavailableError do
    subject(:error) { described_class.new("/foo.bottle.tar.gz", "foo/1.0/.brew/foo.rb") }

    let(:formula) { instance_double(Formula, full_name: "foo") }

    it(:to_s) { expect(error.to_s).to include("This bottle does not contain the formula file") }
  end

  describe BuildFlagsError do
    subject(:error) { described_class.new(["-s"]) }

    it(:to_s) { expect(error.to_s).to match(/flag:\s+-s\nrequires build tools/) }
  end

  describe CyclicDependencyError do
    subject(:error) { described_class.new([%w[foo bar], ["baz"]]) }

    it(:to_s) { expect(error.to_s).to eq("The following packages contain cyclic dependencies:\n  foo and bar\n") }
  end
end
