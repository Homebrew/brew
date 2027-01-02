# typed: true
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/tests"
require "parallel_tests/rspec/runner"

RSpec.describe Homebrew::DevCmd::Tests do
  it_behaves_like "parseable arguments"
  it_behaves_like "a documented command", "tests"

  shared_context "with the test command environment" do
    subject(:tests) { described_class.new(args) }

    let(:args) { [] }

    before do
      allow(Utils::GemSetup).to receive_messages(valid_gem_groups: [], install_bundler_gems!: nil)
      allow(tests).to receive_messages(setup_environment!: nil, check_test_environment!: nil)
    end
  end

  describe "#run_specs" do
    include_context "with the test command environment"

    let(:args) { ["--changed", "--no-parallel", "--seed=42"] }

    it "runs the selected specs without rediscovering them" do
      expect(tests).to receive(:system).with("bundle", "exec", "rspec", any_args, "--", "test/warnings_spec.rb")
                                       .and_invoke(->(*) { system "/usr/bin/true" })

      tests.run_specs(["test/warnings_spec.rb"])
    end
  end

  describe "#run" do
    include_context "with the test command environment"

    context "when changed tests only run on another OS that is not simulated" do
      let(:args) { ["--changed", "--generic"] }
      let(:changed_file) do
        if OS.linux?
          "Library/Homebrew/os/mac/xcode.rb"
        else
          "Library/Homebrew/os/linux/ld.rb"
        end
      end

      before do
        allow(Utils::Git).to receive(:changed_files).and_return([changed_file])
      end

      it "does not invoke RSpec", :aggregate_failures do
        expect(tests).not_to receive(:system)

        expect { tests.run }.to output(/No tests are available to run on this operating system/).to_stderr
      end
    end

    context "when every selected test requires another OS that is not simulated" do
      let(:args) do
        native_spec = OS.linux? ? "os/mac" : "os/linux"
        ["--generic", "--only=#{native_spec},#{native_spec}:9"]
      end

      it "fails instead of reporting success without running the test", :aggregate_failures do
        expect(tests).not_to receive(:system)

        expect { tests.run }.to raise_error(UsageError, /No tests are available to run on this operating system/)
      end
    end

    context "when loading tests without running examples" do
      let(:args) { ["--load-only", "--no-parallel", "--only=warnings,exceptions"] }

      let(:invoked_arguments) do
        invoked_arguments = T.let([], T::Array[String])
        allow(tests).to receive(:system) do |*arguments|
          invoked_arguments = arguments
          system "/usr/bin/true"
        end

        tests.run
        invoked_arguments
      end

      it "loads each selected file in a separate RSpec process" do
        expect(invoked_arguments)
          .to start_with("bundle", "exec", "parallel_rspec")
          .and array_including_cons("--test-file-limit", "1", "-n", "1", "--")
          .and include("--dry-run").and end_with("--", "test/warnings_spec.rb", "test/exceptions_spec.rb")
      end
    end

    context "when loading a line-qualified test" do
      let(:args) { ["--load-only", "--only=warnings:7"] }

      it "loads the entire file" do
        invoked_arguments = T.let([], T::Array[String])
        allow(tests).to receive(:system) do |*arguments|
          invoked_arguments = arguments
          system "/usr/bin/true"
        end

        tests.run

        expect(invoked_arguments).to end_with("--", "test/warnings_spec.rb")
      end
    end

    context "when sharding tests" do
      let(:args) { ["--shard=2/2"] }

      let(:invoked_arguments) { T.let([], T::Array[String]) }

      let(:specs) { %w[test/a_spec.rb test/b_spec.rb test/c_spec.rb test/d_spec.rb] }

      before do
        ENV["CI"] = "1"
        allow(Dir).to receive(:glob).with("test/**/*_spec.rb")
                                    .and_return(%w[test/a_spec.rb test/b_spec.rb test/c_spec.rb test/d_spec.rb])
        allow(tests).to receive(:system) do |*arguments|
          invoked_arguments.replace(arguments)
          system "/usr/bin/true"
        end
      end

      it "runs only the selected shard", :aggregate_failures, :every_os do
        expect(ParallelTests::RSpec::Runner).to receive(:tests_in_groups)
          .with(specs, 2, runtime_log: "tests/parallel_runtime_rspec.log")
          .and_return([
            %w[test/a_spec.rb test/c_spec.rb],
            %w[test/b_spec.rb test/d_spec.rb],
          ])
        tests.run
        expect(invoked_arguments).to end_with("--", "test/b_spec.rb", "test/d_spec.rb")
      end
    end
  end

  describe "#run when grouping parallel tests" do
    include_context "with the test command environment"

    def invoked_arguments
      captured = T.let([], T::Array[String])
      allow(tests).to receive(:system) do |*arguments|
        captured = arguments
        system "/usr/bin/true"
      end
      tests.run
      captured
    end

    let(:log_path) { "#{HOMEBREW_CACHE}/parallel_runtime_rspec.log" }

    before do
      # The log lives in `HOMEBREW_CACHE` locally and in `tests/` on CI, so pin
      # the local path rather than inheriting whichever the runner happens to be.
      ENV.delete("CI")
      allow(Dir).to receive(:glob).with("test/**/*_spec.rb")
                                  .and_return(%w[test/a_spec.rb test/b_spec.rb])
    end

    it "groups by recorded runtime rather than file size" do
      expect(invoked_arguments).to array_including_cons("--runtime-log", log_path)
    end

    it "records the runtimes of a full run" do
      invoked_arguments

      expect(ENV.fetch("PARALLEL_RSPEC_LOG_PATH")).to eq(log_path)
    end

    it "groups by the cached log on CI" do
      ENV["CI"] = "1"

      expect(invoked_arguments).to array_including_cons("--runtime-log", "tests/parallel_runtime_rspec.log")
    end

    context "with tests for each operating system on CI, which does not simulate any" do
      let(:native_specs) do
        [("test/os/mac/xcode_spec.rb" if OS.mac?), ("test/os/linux/ld_spec.rb" if OS.linux?)].compact
      end

      before do
        ENV["CI"] = "1"
        allow(Dir).to receive(:glob).with("test/**/*_spec.rb")
                                    .and_return(%w[test/cask/cask_spec.rb test/cask_spec.rb
                                                   test/os/mac/xcode_spec.rb test/os/linux/ld_spec.rb])
      end

      it "includes cask files while excluding files for other systems" do
        expect(invoked_arguments).to end_with("--", "test/cask/cask_spec.rb", "test/cask_spec.rb", *native_specs)
      end

      it "only excludes examples for other systems" do
        excluded_tags = [("~needs_macos" unless OS.mac?), ("~needs_linux" unless OS.linux?)].compact

        expect(invoked_arguments.grep(/\A~needs_(?:macos|linux)\z/)).to eq(excluded_tags)
      end
    end

    context "with generic and online tests" do
      let(:args) { ["--generic", "--online"] }

      it "uses a separate runtime log for both modes" do
        expect(invoked_arguments)
          .to array_including_cons("--runtime-log", "#{HOMEBREW_CACHE}/parallel_runtime_rspec.generic.online.log")
      end
    end

    context "with profiling" do
      let(:args) { ["--profile=5"] }

      it "passes the requested example count to RSpec" do
        expect(invoked_arguments).to array_including_cons("--profile", "5")
      end
    end

    context "when exiting on the first failure" do
      let(:args) { ["--fail-fast"] }

      it "does not replace the recorded runtimes" do
        invoked_arguments

        expect(ENV.fetch("PARALLEL_RSPEC_LOG_PATH")).to eq("#{log_path}.partial")
      end
    end

    context "when only one shard is selected" do
      let(:args) { ["--shard=1/2"] }

      before do
        allow(ParallelTests::RSpec::Runner).to receive(:tests_in_groups)
          .with(%w[test/a_spec.rb test/b_spec.rb], 2, runtime_log: log_path)
          .and_return([%w[test/a_spec.rb], %w[test/b_spec.rb]])
      end

      it "records timings for this shard separately from the full suite" do
        invoked_arguments

        expect(ENV.fetch("PARALLEL_RSPEC_LOG_PATH")).to eq("#{log_path}.shard-1-of-2")
      end

      it "uses a previous shard run to balance its workers" do
        Pathname("#{log_path}.shard-1-of-2").write("test/a_spec.rb:3.0\n")

        expect(invoked_arguments).to array_including_cons("--runtime-log", "#{log_path}.shard-1-of-2")
      end
    end

    context "when only changed files are selected" do
      let(:args) { ["--changed"] }

      before do
        allow(Utils::Git).to receive(:changed_files)
          .and_return(["Library/Homebrew/test/warnings_spec.rb"])
      end

      it "does not replace the recorded runtimes" do
        invoked_arguments

        expect(ENV.fetch("PARALLEL_RSPEC_LOG_PATH")).to eq("#{log_path}.partial")
      end
    end

    context "when only some files are selected" do
      let(:args) { ["--only=warnings"] }

      before do
        allow(Dir).to receive(:glob).with("test/{warnings,warnings/**/*}_spec.rb")
                                    .and_return(%w[test/warnings_spec.rb])
      end

      it "still groups by the recorded runtimes" do
        expect(invoked_arguments).to array_including_cons("--runtime-log", log_path)
      end

      it "does not replace the recorded runtimes" do
        invoked_arguments

        expect(ENV.fetch("PARALLEL_RSPEC_LOG_PATH")).to eq("#{log_path}.partial")
      end
    end
  end

  describe "#ensure_test_dependency!" do
    include Test::Helper::Dependencies

    it "fails when a dependency is missing on CI" do
      ENV["CI"] = "1"
      ENV.delete("HOMEBREW_TEST_BOT")

      expect { ensure_test_dependency!(false, "Dependency is not installed.") }
        .to raise_error(RuntimeError, "Dependency is not installed.")
    end

    it "skips when a dependency is missing locally" do
      ENV.delete("CI")

      expect(self).to receive(:skip).with("Dependency is not installed.")
      ensure_test_dependency!(false, "Dependency is not installed.")
    end

    it "skips when a dependency is missing under `brew test-bot`" do
      mktmpdir do |dir|
        spec = dir/"dependency_spec.rb"
        spec.write <<~RUBY
          RSpec.describe "missing dependency" do
            it("skips") { ensure_test_dependency!(false, "Dependency is not installed.") }
          end
        RUBY
        output, status = Open3.capture2e(
          {
            "CI" => "1", "HOMEBREW_TEST_BOT" => "1", "HOMEBREW_TESTS_COVERAGE" => nil,
            # Use a separate test prefix and cache from the running suite.
            "HOMEBREW_TEST_TMPDIR" => nil
          },
          "bundle", "exec", "rspec",
          "--require", (HOMEBREW_LIBRARY_PATH/"test/spec_helper").to_s, spec.to_s
        )

        expect(status.exitstatus).to eq(0), output
      end
    end
  end

  describe Test::Helper::Dependencies, ".unexpected_ci_skips" do
    def example_with(status, **metadata)
      reason = "missing tool" if status == :pending
      result = instance_double(RSpec::Core::Example::ExecutionResult, status:, pending_message: reason)
      instance_double(RSpec::Core::Example, execution_result: result, metadata:, location: "spec.rb:1",
                                            full_description: "example")
    end

    before do
      allow(OS).to receive_messages(mac?: false, linux?: true)
      ENV.delete("HOMEBREW_TEST_ONLINE")
    end

    it "allows incompatible OS and network requirements on an offline Linux runner" do
      expect(described_class.unexpected_ci_skips([
        example_with(nil, needs_macos: true), example_with(nil, needs_network: true),
        example_with(nil, needs_generic_os: true), example_with(:passed), example_with(:failed)
      ])).to be_empty
    end

    it "reports pending and filtered examples on an eligible runner" do
      ENV["HOMEBREW_TEST_ONLINE"] = "1"
      examples = [example_with(:pending), example_with(nil, needs_linux: true, needs_network: true),
                  example_with(nil, needs_macos: true, needs_linux: true)]
      expect(described_class.unexpected_ci_skips(examples)).to contain_exactly(
        "spec.rb:1 example (missing tool)", "spec.rb:1 example (filtered out)", "spec.rb:1 example (filtered out)"
      )
    end

    context "when RSpec filters out every example" do
      let(:command_result) do
        dir = mktmpdir
        spec = dir/"filtered_spec.rb"
        spec.write <<~RUBY
          RSpec.describe "first group" do
            it("unselected", if: false) {}
          end

          RSpec.describe "second group" do
            it("selected", if: false) {}
          end
        RUBY

        Open3.capture2e(
          { "CI" => "1", "HOMEBREW_TESTS_COVERAGE" => nil },
          "bundle", "exec", "rspec",
          "--require", (HOMEBREW_LIBRARY_PATH/"test/spec_helper").to_s, "#{spec}:6"
        )
      end

      it "reports only the selected line", :aggregate_failures do
        output, status = command_result
        expect(status.exitstatus).to eq(1), output
        expect(output.lines.grep(/ \(filtered out\)$/))
          .to contain_exactly(a_string_ending_with("filtered_spec.rb:6 second group selected (filtered out)\n"))
      end
    end
  end

  describe "#check_test_environment!", :needs_linux do
    subject(:tests) { described_class.new([]) }

    before do
      require "extend/os/linux/dev-cmd/tests"
      require "sandbox"

      allow(Homebrew::EnvConfig).to receive(:sandbox_linux?).and_return(true)
      allow(GitHub::Actions).to receive(:env_set?).and_return(false)
    end

    it "does not require the Linux sandbox when Linux sandboxing is disabled" do
      allow(Homebrew::EnvConfig).to receive(:sandbox_linux?).and_return(false)
      allow(Sandbox).to receive_messages(available?: false, failure_reason: "sandbox unavailable")

      expect { tests.check_test_environment! }.not_to output.to_stderr
    end

    it "raises on GitHub Actions when the Linux sandbox is unavailable" do
      allow(Sandbox).to receive_messages(available?: false, failure_reason: "Landlock is not available.")
      allow(GitHub::Actions).to receive(:env_set?).and_return(true)

      expect { tests.check_test_environment! }.to raise_error(RuntimeError, "Landlock is not available.")
    end

    it "warns instead of failing outside GitHub Actions when the Linux sandbox is unavailable" do
      allow(Sandbox).to receive_messages(available?: false, failure_reason: "Landlock is not available.")

      expect { tests.check_test_environment! }.to output(/Landlock is not available\./).to_stderr
    end

    it "passes when the Linux sandbox is available" do
      allow(Sandbox).to receive(:available?).and_return(true)

      expect { tests.check_test_environment! }.not_to raise_error
    end
  end

  describe "#setup_environment!" do
    subject(:tests) { described_class.new([]) }

    before do
      require "api"

      allow(Homebrew::API).to receive(:fetch_api_files!)
      allow(Homebrew::API::Internal).to receive(:fetch_packages_api!)
    end

    it "prepares the package index for generic tests" do
      expect(Homebrew::API::Internal).to receive(:fetch_packages_api!)

      described_class.new(["--generic"]).setup_environment!
    end

    it "keeps generic cache files out of the sandboxed test home", :aggregate_failures do
      tests.setup_environment!

      expect(ENV.fetch("XDG_CACHE_HOME")).to eq("#{HOMEBREW_CACHE}/tests")
      expect(ENV.fetch("XDG_CACHE_HOME")).not_to start_with("#{Dir.home}/")
    end

    it "keeps generic tool state out of the sandboxed test home", :aggregate_failures do
      tests.setup_environment!

      expect(ENV.fetch("XDG_STATE_HOME")).to eq("#{HOMEBREW_CACHE}/tests-state")
      expect(ENV.fetch("XDG_STATE_HOME")).not_to start_with("#{Dir.home}/")
    end

    it "can disable Sorbet runtime" do
      ENV["HOMEBREW_TESTS_NO_SORBET_RUNTIME"] = "1"
      tests.setup_environment!

      expect([
        ENV.fetch("HOMEBREW_TESTS_NO_SORBET_RUNTIME", nil),
        ENV.fetch("HOMEBREW_SORBET_RUNTIME", nil),
        ENV.fetch("HOMEBREW_SORBET_RECURSIVE", nil),
      ]).to eq(["1", nil, nil])
    end

    it "preserves the nested sandbox opt-in" do
      ENV["HOMEBREW_AVOID_NESTED_SANDBOXING"] = "1"
      tests.setup_environment!

      expect(ENV.fetch("HOMEBREW_AVOID_NESTED_SANDBOXING")).to eq("1")
    end
  end

  describe "#changed_test_files" do
    subject(:changed_test_files) { tests.changed_test_files }

    let(:tests) { described_class.new([]) }

    context "when a spec file changed" do
      let(:changed_file) { "Library/Homebrew/test/cmd/help_spec.rb\n" }

      before do
        allow(Utils::Git).to receive(:changed_files).and_return(changed_file.split("\n"))
      end

      it "includes the changed spec file" do
        expect(changed_test_files).to include("test/cmd/help_spec.rb")
      end
    end

    context "when a non-test Ruby file changed" do
      let(:changed_file) { "Library/Homebrew/cmd/help.rb\n" }

      before do
        allow(Utils::Git).to receive(:changed_files).and_return(changed_file.split("\n"))
      end

      it "maps the file to its corresponding spec" do
        expect(changed_test_files).to include("test/cmd/help_spec.rb")
      end
    end

    test_each_hash({
      "dev-cmd/bump_cask_pr/version"       => "dev-cmd/bump-cask-pr",
      "cmd/update_report/reporter/changes" => "cmd/update-report",
      "tab/tab/lookup"                     => "tab",
      "utils/github/workflows"             => "utils/github",
      "extend/os/mac/diagnostic/xcode"     => "os/mac/diagnostic",
    }) do |file, parent|
      it "falls back to the parent spec for #{file}" do
        allow(Utils::Git).to receive(:changed_files).and_return(["Library/Homebrew/#{file}.rb"])

        expect(changed_test_files).to eq(["test/#{parent}_spec.rb"])
      end
    end

    it "selects the parent directory's specs when there is no single parent spec" do
      allow(Utils::Git).to receive(:changed_files).and_return(["Library/Homebrew/utils/ast/bump.rb"])

      expect(changed_test_files).to match_array(Dir.glob("test/utils/ast/*_spec.rb"))
    end

    it "selects integration tests when the integration test shared context changes" do
      allow(Utils::Git).to receive(:changed_files)
        .and_return(["Library/Homebrew/test/support/helper/spec/shared_context/integration_test.rb"])

      expect(changed_test_files).to include("test/cmd/help_spec.rb").and exclude("test/dev-cmd/tests_spec.rb")
    end

    context "when cask shared context changed" do
      let(:changed_file) do
        "Library/Homebrew/test/support/helper/spec/shared_context/homebrew_cask.rb\n"
      end

      before do
        allow(Utils::Git).to receive(:changed_files).and_return(changed_file.split("\n"))
      end

      it "includes cask tests and excludes non-cask tests", :aggregate_failures do
        expect(changed_test_files).to include("test/cmd/outdated_spec.rb")
        expect(changed_test_files).not_to include("test/cmd/help_spec.rb")
        expect(changed_test_files).not_to include("test/dev-cmd/pr-pull_spec.rb")
        expect(changed_test_files).not_to include("test/cmd/bundle/cleanup_subcommand_spec.rb")
      end
    end
  end
end
