# typed: true
# frozen_string_literal: true

require "dev-cmd/tests"
# Before an example clears the operating system that this process simulates.
require "extend/os/dev-cmd/tests"

RSpec.describe Homebrew::DevCmd::Tests do
  subject(:tests) { described_class.new(args) }

  # `os/os` has tests for Linux, `sandbox/terminal` for a generic OS and `cleaner` for all of them.
  let(:args) { ["--no-parallel", "--only=os/linux/ld,os/os,sandbox/terminal,cleaner,warnings"] }
  let(:rspec_commands) { %w[/usr/bin/true /usr/bin/true /usr/bin/true] }
  # Each RSpec run as the operating system that it simulates and its arguments.
  let(:rspec_runs) do
    rspec_runs = T.let([], T::Array[[T.nilable(String), T::Array[String]]])
    allow(tests).to receive(:system) do |*arguments|
      rspec_runs << [ENV.fetch("HOMEBREW_TEST_SIMULATED_OS", nil), arguments]
      system rspec_commands.fetch(rspec_runs.length - 1)
    end
    tests.run
    rspec_runs
  end

  sig { params(names: String).returns(T::Array[String]) }
  def test_files(*names) = names.map { |name| "test/#{name}_spec.rb" }

  # The filters of a worker that `brew tests` started.
  sig { params(number: String).returns(RSpec::Core::FilterManager) }
  def worker_filters(number)
    ENV["HOMEBREW_TEST_SIMULATED_OSES"] = "linux,generic_os"
    ENV["TEST_ENV_NUMBER"] = number
    RSpec::Core::FilterManager.new.tap do |filter_manager|
      RSpec::Core::ConfigurationOptions.new(["--options", (HOMEBREW_LIBRARY_PATH/".rspec_parallel").to_s])
                                       .configure_filter_manager(filter_manager)
    end
  end

  before do
    %w[CI HOMEBREW_TEST_SIMULATED_OS].each { ENV.delete(it) }
    allow(Utils::GemSetup).to receive_messages(valid_gem_groups: [], install_bundler_gems!: nil)
    allow(tests).to receive_messages(setup_environment!: nil, check_test_environment!: nil)
  end

  describe "#run" do
    it "runs the tests for each other operating system separately with `--no-parallel`", :aggregate_failures do
      expect(rspec_runs.map(&:first)).to eq([nil, "linux", "generic_os"])
      expect(rspec_runs.dig(0, 1))
        .to end_with("~needs_linux", "--", *test_files("os/os", "sandbox/terminal", "cleaner", "warnings"))
      expect(rspec_runs.dig(1, 1))
        .to start_with("bundle", "exec", "rspec")
        .and end_with("--tag", "needs_linux", "--tag", "every_os",
                      "--", *test_files("os/linux/ld", "os/os", "cleaner"))
      expect(rspec_runs.dig(2, 1))
        .to end_with("--tag", "needs_generic_os", "--tag", "every_os",
                     "--", *test_files("sandbox/terminal", "cleaner"))
    end

    context "when running in parallel" do
      let(:args) { ["--only=os/linux/ld,cleaner,warnings"] }

      # The files that `parallel_tests` gives to each worker.
      let(:worker_files) do
        require "parallel_tests/cli"
        require "parallel_tests/rspec/runner"
        worker_files = T.let({}, T::Hash[Integer, T::Array[String]])
        allow(Signal).to receive(:trap)
        allow(ParallelTests::RSpec::Runner).to receive(:run_tests) do |files, worker, *|
          worker_files[worker] = files
          { exit_status: 0 }
        end
        ParallelTests::CLI.new.run(["--type", "rspec", "--quiet", *parallel_rspec_arguments])
        worker_files
      end
      let(:parallel_rspec_arguments) { rspec_runs.fetch(0).fetch(1).drop(3) }

      it "gives the tests for each other operating system an extra worker of their own", :aggregate_failures do
        ENV["PARALLEL_TEST_PROCESSORS"] = "4"
        linux_files = %w[os/linux/ld cleaner].map { |name| (HOMEBREW_LIBRARY_PATH/"test/#{name}_spec.rb").to_s }

        simulating_linux, simulating_generic_os, *others = worker_files.sort.map(&:last)

        expect([simulating_linux, simulating_generic_os]).to eq([linux_files, linux_files.last(1)])
        expect(others).to contain_exactly(["test/cleaner_spec.rb"], ["test/warnings_spec.rb"])
        expect(parallel_rspec_arguments).to include("-n", "6")
        expect(rspec_runs.length).to eq(1)
      end

      test_each([["", "linux"], ["2", "generic_os"]]) do |number, os|
        it "simulates #{os} in worker #{number.inspect}, which only runs the tests for it" do
          expect([worker_filters(number).inclusions.rules, ENV.fetch("HOMEBREW_TEST_SIMULATED_OS")])
            .to eq([{ "needs_#{os}": true, every_os: true }, os])
        end
      end

      it "does not simulate anything in the other workers", :aggregate_failures do
        expect(worker_filters("3").exclusions.rules).to include(needs_linux: true, needs_generic_os: true)
        expect(ENV.fetch("HOMEBREW_TEST_SIMULATED_OS", nil)).to be_nil
      end
    end

    it "fails when a simulated test fails" do
      rspec_commands.replace(%w[/usr/bin/true /usr/bin/false /usr/bin/true])
      rspec_runs

      expect(Homebrew).to have_failed
    end

    context "when only tests for Linux are selected" do
      let(:args) { ["--only=os/linux/ld:9"] }

      it "only runs them by simulating it" do
        expect(rspec_runs.map { |simulated_os, arguments| [simulated_os, arguments.last] })
          .to eq([["linux", "test/os/linux/ld_spec.rb:9"]])
      end
    end

    context "when only tests for Linux are selected with `--debug`" do
      let(:args) { ["--debug", "--only=os/linux/ld"] }

      it "loads the debugger" do
        rspec_runs

        expect(ENV.fetch("HOMEBREW_DEBUG")).to eq("1")
      end
    end

    context "when running on CI" do
      let(:args) { ["--no-parallel", "--only=os/os"] }

      it "does not simulate Linux, as CI has Linux runners" do
        ENV["CI"] = "1"

        expect(rspec_runs.map(&:first)).to eq([nil])
      end
    end

    context "when a line of a file that has tests for Linux is selected" do
      let(:args) { ["--only=os/os:12"] }

      it "also runs it by simulating Linux, as it may be one of them" do
        expect(rspec_runs.map { |simulated_os, arguments| [simulated_os, arguments.last] })
          .to eq([[nil, "test/os/os_spec.rb:12"], ["linux", "test/os/os_spec.rb:12"]])
      end
    end

    context "when a line of a file without tests for Linux is selected" do
      let(:args) { ["--only=warnings:12"] }

      it "does not simulate Linux" do
        expect(rspec_runs.map(&:first)).to eq([nil])
      end
    end

    context "when exiting on the first failure" do
      let(:args) { ["--fail-fast", "--no-parallel", "--only=os/os"] }

      it "does not simulate Linux after a failure" do
        rspec_commands.replace(%w[/usr/bin/false /usr/bin/true])

        expect(rspec_runs.map(&:first)).to eq([nil])
      end
    end

    test_each(%w[--generic --load-only --stackprof]) do |switch|
      context "with `#{switch}`" do
        let(:args) { [switch, "--only=os/os"] }

        it "does not simulate Linux" do
          allow(Utils::Browser).to receive(:open)
          allow(SystemCommand).to receive(:safe_system)

          expect(rspec_runs.map(&:first)).to eq([nil])
        end
      end
    end
  end
end
