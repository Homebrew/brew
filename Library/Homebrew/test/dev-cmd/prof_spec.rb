# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/prof"

RSpec.describe Homebrew::DevCmd::Prof do
  it_behaves_like "parseable arguments"

  describe "#initialize" do
    it "suggests `--` for an invalid option that may be meant for the profiled command" do
      expect { described_class.new(["list", "-r"]) }
        .to raise_error(OptionParser::InvalidOption)
        .and output("Try `brew prof -- list -r` instead.\n").to_stdout
        .and output.to_stderr
    end
  end

  describe "#run" do
    sig { returns(T::Hash[String, String]) }
    let(:prefix_env) do
      { "HOMEBREW_MACOS_ARM_DEFAULT_PREFIX" => "/arm", "HOMEBREW_LINUX_DEFAULT_PREFIX" => "/linux" }
    end

    before do
      prefix_env.each { |name, prefix| stub_const(name, prefix) }
      allow(Utils::GemSetup).to receive(:install_bundler_gems!)
      allow(Utils::GemSetup).to receive(:setup_gem_environment!)
      allow(SystemCommand).to receive(:safe_system)
    end

    it "refuses to profile an external Bash command" do
      script = mktmpdir/"brew-external.sh"
      script.write "#!/bin/bash\n"
      script.chmod 0755
      ENV["PATH"] = "#{script.dirname}:#{ENV.fetch("PATH")}"

      expect { described_class.new(["external.sh"]).run }
        .to raise_error(UsageError, /`external\.sh` is a Bash command!\nTry `brew benchmark --exec` for bench/)
    end

    it "refuses to profile an unknown command" do
      expect { described_class.new(["nonexistent-command"]).run }
        .to raise_error(UsageError, /`nonexistent-command` is an unknown command!/)
    end

    it "refuses to profile an aliased Bash command that also has a Ruby file" do
      allow(SystemCommand).to receive(:safe_system)
      allow($stdout).to receive(:tty?).and_return(false)

      expect { described_class.new(["up"]).run }.to raise_error(UsageError, /`up` is a Bash command!/)
    end

    context "without a TTY" do
      sig { returns(Homebrew::DevCmd::Prof) }
      let!(:prof) { described_class.new(["help"]) }

      before { allow($stdout).to receive(:tty?).and_return(false) }

      it "does not open HTML profiles", :aggregate_failures do
        expect(SystemCommand).to receive(:safe_system)
          .with("ruby-prof", "--printer=call_stack", "--file=prof/call_stack.html",
                Utils::Path.resolved_path(HOMEBREW_LIBRARY_PATH/"brew.rb"), "--", args: ["help"], env: prefix_env)
        expect(Utils::Browser).not_to receive(:open)

        prof.run
      end
    end

    context "with StackProf" do
      sig { returns(Homebrew::DevCmd::Prof) }
      subject(:prof) { described_class.new(["--stackprof", "help"]) }

      before do
        allow($stdout).to receive(:tty?).and_return(false)
        allow(SystemCommand).to receive(:safe_system)
      end

      it "sets the default prefixes only for the profiled command", :aggregate_failures do
        expect(prof).to receive(:system) { expect(ENV.slice(*prefix_env.keys)).to eq(prefix_env) }
        prof.run
        expect(ENV.keys & prefix_env.keys).to be_empty
      end
    end

    context "with Vernier" do
      sig { returns(Homebrew::DevCmd::Prof) }
      subject(:prof) { described_class.new(["--vernier", "commands"]) }

      before { allow(prof).to receive_messages(ohai: nil, puts: nil) }

      sig { returns(T::Array[T.any(String, Pathname)]) }
      let(:ruby_args) do
        [
          RUBY_PATH,
          "-I",
          (Pathname(Gem::Specification.find_by_name("vernier").full_gem_path)/"lib").to_s,
          "-r",
          "vernier/autorun",
          "-r",
          (HOMEBREW_LIBRARY_PATH/"prof/vernier_fork_guard").to_s,
          Utils::Path.resolved_path(HOMEBREW_LIBRARY_PATH/"brew.rb"),

        ]
      end

      it "runs Vernier without passing it to child Ruby processes" do
        env = {
          **prefix_env,
          "HOMEBREW_SPAWN_SYSTEM"       => "1",
          "VERNIER_ALLOCATION_INTERVAL" => "500",
          "VERNIER_OUTPUT"              => "prof/vernier.json",
        }
        expect(SystemCommand).to receive(:safe_system).with(*ruby_args, args: ["commands"], env:)
        prof.run
      end
    end

    context "with phase timings" do
      sig { returns(Homebrew::DevCmd::Prof) }
      subject(:prof) { described_class.new(["--timings", "help"]) }

      before { allow(prof).to receive(:ohai) }

      sig { returns(T::Array[T.any(String, Pathname)]) }
      let(:command) do
        [*HOMEBREW_RUBY_EXEC_ARGS, Utils::Path.resolved_path(HOMEBREW_LIBRARY_PATH/"brew.rb"), "help"]
      end

      it "records phase timings without loading a sampling profiler", :aggregate_failures do
        expect(Utils::GemSetup).not_to receive(:install_bundler_gems!)
        expect(Utils::GemSetup).not_to receive(:setup_gem_environment!)
        expect(SystemCommand).to receive(:safe_system)
          .with(*command, env: { **prefix_env, "HOMEBREW_PHASE_TIMINGS" => "prof/timings.json" })
        prof.run
      end
    end
  end

  describe "integration tests", :integration_test, :needs_network do
    after do
      FileUtils.rm_f [
        HOMEBREW_LIBRARY_PATH/"prof/call_stack.html",
        HOMEBREW_LIBRARY_PATH/"prof/d3-flamegraph.html",
        HOMEBREW_LIBRARY_PATH/"prof/stackprof.dump",
        HOMEBREW_LIBRARY_PATH/"prof/timings.json",
        HOMEBREW_LIBRARY_PATH/"prof/vernier.json",
      ]
    end

    it "works using ruby-prof (the default)" do
      expect { brew "prof", "help", "HOMEBREW_BROWSER" => "echo" }
        .to output(/^Example usage:/).to_stdout
        .and not_to_output.to_stderr
        .and be_a_success
    end

    it "works using stackprof" do
      expect { brew "prof", "--stackprof", "help", "HOMEBREW_BROWSER" => "echo" }
        .to output(/^Example usage:/).to_stdout
        .and not_to_output.to_stderr
        .and be_a_success
    end

    it "works using vernier with child processes" do
      expect { brew "prof", "--vernier", "config" }
        .to output(/^HOMEBREW_VERSION:/).to_stdout
        .and be_a_success
    end

    context "with a forced fetch" do
      before { setup_test_formula "testball" }

      sig { returns(T::Array[String]) }
      let(:phases) do
        timings = JSON.parse((HOMEBREW_LIBRARY_PATH/"prof/timings.json").read)
        timings.fetch("events").map { |event| event.fetch("phase") }
      end

      it "records fetch phases", :aggregate_failures do
        env = { "HOMEBREW_NO_INSTALL_FROM_API" => "1" }
        expect { brew "prof", "--timings", "--", "fetch", "--force", "testball", env }.to be_a_success
        expect(phases).to include("startup", "cli_parse", "command_load", "formula_resolution", "formula_inflation",
                                  "download_enqueue", "curl_body", "checksum", "symlink")
      end
    end
  end
end
