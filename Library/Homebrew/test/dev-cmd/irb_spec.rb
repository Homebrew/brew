# typed: true
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/irb"

RSpec.describe Homebrew::DevCmd::Irb do
  it_behaves_like "parseable arguments"

  it "disables the Pry option" do
    expect { described_class.new(["--pry"]) }
      .to raise_error(MethodDeprecatedError, /disabled.*default IRB backend.*Pry is largely unmaintained upstream/i)
  end

  it "shows example commands without starting a shell", :aggregate_failures do
    command = described_class.new(["--examples"])
    expect(command).not_to receive(:exec)

    expect { command.run }
      .to output(/\A'v8'\.f # => instance of the v8 formula\n.*^:tsh\.c\.livecheck_defined\?\n\z/m).to_stdout
  end

  it "starts IRB with Homebrew's load path, configuration and arguments", :aggregate_failures do
    command = described_class.new(["script.rb"])
    expect(command).to receive(:exec).with(
      File.join(RbConfig::CONFIG["bindir"], "irb"), "-I", $LOAD_PATH.join(File::PATH_SEPARATOR), "script.rb"
    )

    expect { command.run }.to output(<<~EOS).to_stdout
      ==> Interactive Homebrew Shell
      Example commands available with: `brew irb --examples`
    EOS
    expect(ENV.fetch("IRBRC")).to eq((HOMEBREW_LIBRARY_PATH/"brew_irbrc").to_s)
  end

  describe "integration test" do
    let(:history_file) { Pathname("#{Dir.home}/.brew_irb_history") }

    after do
      history_file.delete if history_file.exist?
    end

    it "starts an interactive Homebrew shell session", :integration_test do
      setup_test_formula "testball"

      irb_test = HOMEBREW_TEMP/"irb-test.rb"
      irb_test.write <<~RUBY
        "testball".f
        :testball.f
        exit
      RUBY

      # Coverage integration tests can load `io-console` before `irb`; Linux
      # may warn when `irb` loads the native extension again.
      expect { brew "irb", irb_test }
        .to output(/Interactive Homebrew Shell.*<Formula testball \(stable\)/m).to_stdout
        .and be_a_success

      # TODO: newer Ruby only supports history saving in interactive sessions
      #       and not if you feed in data from a file or stdin like we are doing here.
      #       The test will need to be adjusted for this to work.
      # expect(history_file).to exist
    end
  end
end
