# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/cat"

RSpec.describe Homebrew::DevCmd::Cat do
  it_behaves_like "parseable arguments"

  context "when using bat" do
    sig { returns(Homebrew::DevCmd::Cat) }
    subject(:cat) { described_class.new(["testball"]) }

    sig { returns(Pathname) }
    let(:formula_file) { Formulary.find_formula_in_tap("testball", CoreTap.instance) }

    before do
      formula_file.dirname.mkpath
      formula_file.write <<~RUBY
        class Testball < Formula
          url "https://brew.sh/testball-1.0"
        end
      RUBY
      CoreTap.instance.clear_cache

      formula = instance_double(Formula)
      allow(Homebrew::EnvConfig).to receive(:bat?).and_return(true)
      allow(Formula).to receive(:[]).with("bat").and_return(formula)
      allow(formula).to receive(:ensure_installed!).with(
        reason:           "displaying <formula>/<cask> source",
        output_to_stderr: true,
        executable:       "bat",
      ).and_return(Pathname.new("/usr/bin/bat"))
      allow(SystemCommand).to receive(:safe_system)
    end

    it "uses a system bat when configured" do
      expect(SystemCommand).to receive(:safe_system).with(Pathname.new("/usr/bin/bat"), args: [formula_file])

      cat.run
    end

    it "preserves the native configuration path" do
      ENV["BAT_CONFIG_PATH"] = "/tmp/bat.conf"
      ENV["HOMEBREW_BAT_CONFIG_PATH"] = nil

      cat.run

      expect(ENV.fetch("BAT_CONFIG_PATH", nil)).to eq("/tmp/bat.conf")
    end

    it "deprecates the Homebrew configuration path" do
      ENV["HOMEBREW_BAT_CONFIG_PATH"] = "/tmp/legacy-bat.conf"

      expect { cat.run }.to raise_error(MethodDeprecatedError, /HOMEBREW_BAT_CONFIG_PATH.*\$BAT_CONFIG_PATH/)
    end

    it "preserves the legacy configuration override during deprecation" do
      ENV["BAT_CONFIG_PATH"] = "/tmp/bat.conf"
      ENV["HOMEBREW_BAT_CONFIG_PATH"] = "/tmp/legacy-bat.conf"
      allow(Homebrew::EnvConfig).to receive(:odeprecated)

      cat.run

      expect(ENV.fetch("BAT_CONFIG_PATH")).to eq("/tmp/legacy-bat.conf")
    end

    it "preserves the native theme" do
      ENV["BAT_THEME"] = "ansi"
      ENV["HOMEBREW_BAT_THEME"] = nil

      cat.run

      expect(ENV.fetch("BAT_THEME", nil)).to eq("ansi")
    end

    it "deprecates the Homebrew theme" do
      ENV["HOMEBREW_BAT_THEME"] = "ansi"

      expect { cat.run }.to raise_error(MethodDeprecatedError, /HOMEBREW_BAT_THEME.*\$BAT_THEME/)
    end

    it "preserves the legacy theme override during deprecation" do
      ENV["BAT_THEME"] = "ansi"
      ENV["HOMEBREW_BAT_THEME"] = "Monokai Extended"
      allow(Homebrew::EnvConfig).to receive(:odeprecated)

      cat.run

      expect(ENV.fetch("BAT_THEME")).to eq("Monokai Extended")
    end
  end

  context "when a source file doesn't exist" do
    before { allow(Homebrew::EnvConfig).to receive(:bat?).and_return(false) }

    it "suggests `brew info --github` for a missing formula", :aggregate_failures do
      expect(SystemCommand).not_to receive(:safe_system)

      expect { described_class.new(["--formula", "missing"]).run }.to output(<<~EOS).to_stderr
        Error: #{CoreTap.instance.path}/Formula/missing.rb's source doesn't exist on disk.
        The name may be wrong, or the tap hasn't been tapped. Instead try:
          brew info --github --formula missing
      EOS
      expect(Homebrew).to have_failed
    end

    it "suggests `brew info --github` for a missing cask", :aggregate_failures do
      expect(SystemCommand).not_to receive(:safe_system)

      expect { described_class.new(["--cask", "missing"]).run }.to output(<<~EOS).to_stderr
        Error: missing's source doesn't exist on disk.
        The name may be wrong, or the tap hasn't been tapped. Instead try:
          brew info --github --cask missing
      EOS
      expect(Homebrew).to have_failed
    end
  end

  it "prints the content of a given Formula and Cask", :cask, :integration_test do
    formula_file = setup_test_formula "testball"

    cask_source = Regexp.escape((CoreCaskTap.instance.cask_dir/"local-caffeine.rb").read)
    expect { brew "cat", "testball", "local-caffeine" }
      .to output(/#{Regexp.escape(formula_file.read)}.*#{cask_source}/m).to_stdout
      .and not_to_output.to_stderr
      .and be_a_success
  end
end
