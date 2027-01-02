# typed: strict
# frozen_string_literal: true

require "cmd/--env"
require "cmd/shared_examples/args_parse"

RSpec.describe Homebrew::Cmd::Env do
  it_behaves_like "parseable arguments"

  describe "--shell=bash", :integration_test do
    it "prints the Homebrew build environment variables in Bash syntax", :aggregate_failures do
      setup_test_formula "testball"
      path = [Superenv.bin&.parent, HOMEBREW_PREFIX].compact.join(File::PATH_SEPARATOR)
      expect { brew "--env", "--shell=bash" }
        .to output(/export CMAKE_PREFIX_PATH=#{Regexp.quote(path)}$/).to_stdout
        .and not_to_output.to_stderr
        .and be_a_success
      expect { brew "--env", "--shell=bash", "testball" }
        .to output(/export CMAKE_PREFIX_PATH=#{Regexp.quote(path)}$/).to_stdout
        .and not_to_output.to_stderr
        .and be_a_success
    end
  end

  describe "#run" do
    before do
      env = ENV.to_hash.extend(EnvActivation)
      # `ENV` deletes a variable that is set to `nil`, unlike a `Hash`.
      allow(env).to receive(:to_h) { env.compact }
      stub_const("ENV", env)
    end

    it "prints Bash exports when stdout is not a TTY" do
      expect { described_class.new([]).run }.to output(/^export MAKEFLAGS=-j\d+$/).to_stdout
    end

    it "prints a plain list when stdout is a TTY" do
      allow_any_instance_of(StringIO).to receive(:tty?).and_return(true)

      expect { described_class.new([]).run }.to output(/^MAKEFLAGS: -j\d+$/).to_stdout
    end

    it "prints a plain list with --plain" do
      expect { described_class.new(["--plain"]).run }.to output(/^MAKEFLAGS: -j\d+$/).to_stdout
    end

    it "prints exports for the parent shell with --shell=auto" do
      allow(Utils::Shell).to receive(:parent).and_return(:fish)

      expect { described_class.new(["--shell=auto"]).run }.to output(/^set -gx MAKEFLAGS -j\d+$/).to_stdout
    end
  end
end
