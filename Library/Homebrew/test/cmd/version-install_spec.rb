# typed: true
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "cmd/version-install"

RSpec.describe Homebrew::Cmd::VersionInstall do
  subject(:version_install) { described_class.new(args) }

  let(:formulary_factory) { ->(ref, **_opts) { raise FormulaUnavailableError, ref } }
  let(:installed_taps) { [] }
  let(:args) { [formula, version] }

  def tap_name = "tester/homebrew-versions"
  def versioned_name = "#{formula}@#{version}"

  def version = "1.2"
  def formula = "foo"

  before do
    unless RSpec.current_example&.metadata&.key?(:integration_test)
      allow(Tap).to receive(:installed).and_return(installed_taps)
      allow(Formula).to receive(:installed_formula_names).and_return([])
      allow(Homebrew::EnvConfig).to receive(:no_github_api?).and_return(true)
      allow(Formulary).to receive(:factory) { |ref, **opts| formulary_factory.call(ref, **opts) }
    end
  end

  it_behaves_like "parseable arguments"

  it "recognises an installed versioned Formula", :integration_test do
    setup_test_formula "testball@0.1", tab_attributes: { installed_on_request: true }

    expect { brew "version-install", "testball", "0.1" }
      .to output(/testball@0\.1 is already installed/).to_stdout
      .and not_to_output.to_stderr
      .and be_a_success
  end

  context "without a version" do
    let(:args) { [formula] }

    it "explains how to specify one" do
      expect { version_install.run }
        .to raise_error(UsageError, /Specify a version with <formula> <version> or <formula>@<version>\./)
    end
  end

  context "when the versioned formula is already installed" do
    before { allow(Formula).to receive(:installed_formula_names).and_return([versioned_name]) }

    it "skips installation" do
      expect(SystemCommand).not_to receive(:safe_system)

      version_install.run
    end
  end

  context "when a tap already contains the versioned formula" do
    let(:existing_tap) do
      instance_double(
        Tap,
        name:                  "alice/homebrew-versions",
        formula_files_by_name: { versioned_name => Pathname("/tmp/#{versioned_name}.rb") },
      )
    end
    let(:installed_taps) { [existing_tap] }
    let(:formulary_factory) do
      lambda do |ref, **_opts|
        return instance_double(Formula, full_name: install_target) if ref == versioned_name

        raise FormulaUnavailableError, ref
      end
    end

    def install_target = "alice/homebrew-versions/#{versioned_name}"

    before do
      allow(existing_tap).to receive(:to_s).and_return("alice/homebrew-versions")
    end

    context "when a different provider was requested" do
      let(:args) { ["homebrew/core/foo", version] }
      let(:formulary_factory) do
        lambda do |ref, **_opts|
          return instance_double(Formula, full_name: install_target) if ref == install_target

          raise FormulaUnavailableError, ref
        end
      end

      def install_target = "homebrew/core/#{versioned_name}"

      it "keeps the requested provider" do
        expect(SystemCommand).to receive(:safe_system)
          .with(HOMEBREW_BREW_FILE, args: ["install", install_target])
          .once

        version_install.run
      end
    end

    it "installs from the existing tap extraction" do
      expect(SystemCommand).to receive(:safe_system)
        .with(HOMEBREW_BREW_FILE, args: ["install", install_target])
        .once

      version_install.run
    end
  end

  context "with formula@version input" do
    let(:args) { ["#{formula}@#{version}"] }
    let(:versioned_formula) { instance_double(Formula, full_name: "homebrew/core/#{versioned_name}") }
    let(:formulary_factory) do
      lambda do |ref, **_opts|
        return versioned_formula if ref == "#{formula}@#{version}"

        raise FormulaUnavailableError, ref
      end
    end

    def install_target = "homebrew/core/#{versioned_name}"

    it "installs a versioned formula that already exists" do
      expect(SystemCommand).to receive(:safe_system)
        .with(HOMEBREW_BREW_FILE, args: ["install", install_target])
        .once

      version_install.run
    end
  end

  context "when the current formula matches the requested version" do
    let(:current_formula) { instance_double(Formula, full_name: "homebrew/core/#{formula}", name: formula, version:) }
    let(:formulary_factory) do
      lambda do |ref, **_opts|
        return current_formula if ref == formula
        raise FormulaUnavailableError, ref if ref == "#{formula}@#{version}"

        raise "Unexpected ref: #{ref}"
      end
    end

    def install_target = "homebrew/core/#{formula}"

    it "installs the current formula" do
      expect(SystemCommand).to receive(:safe_system)
        .with(HOMEBREW_BREW_FILE, args: ["install", install_target])
        .once

      version_install.run
    end

    context "when the current formula is already installed" do
      before { allow(Formula).to receive(:installed_formula_names).and_return([formula]) }

      it "skips installation" do
        expect(SystemCommand).not_to receive(:safe_system)

        version_install.run
      end
    end
  end

  context "when extracting into a tap" do
    let(:tap_installed) { false }
    let(:tap) { instance_double(Tap, name: tap_name, installed?: tap_installed) }

    before do
      allow(User).to receive(:current).and_return("tester")
      allow(tap).to receive(:to_s).and_return(tap_name)
      allow(Tap).to receive(:fetch).with(tap_name).and_return(tap)
    end

    it "extracts into a new tap when needed", :aggregate_failures do
      expect(SystemCommand).to receive(:safe_system)
        .with(HOMEBREW_BREW_FILE, args: ["tap-new", "--no-git", tap_name])
        .ordered
      expect(SystemCommand).to receive(:safe_system)
        .with(HOMEBREW_BREW_FILE, args: ["extract", formula, tap_name, "--version=#{version}"])
        .ordered
      expect(SystemCommand).to receive(:safe_system)
        .with(HOMEBREW_BREW_FILE, args: ["install", "#{tap_name}/#{versioned_name}"])
        .ordered

      version_install.run
    end

    context "with GitHub API credentials" do
      before do
        allow(Homebrew::EnvConfig).to receive(:no_github_api?).and_return(false)
        allow(GitHub::API).to receive(:credentials_type).and_return(:env_token)
        allow(SystemCommand).to receive(:safe_system)
      end

      it "names the tap after the GitHub user" do
        allow(User).to receive(:current).and_return("local")
        allow(GitHub).to receive(:user).and_return({ "login" => "tester" })
        expect(Tap).to receive(:fetch).with(tap_name).and_return(tap)

        version_install.run
      end

      it "names the tap after the local user when the GitHub user cannot be fetched" do
        allow(GitHub).to receive(:user).and_raise(GitHub::API::HTTPNotFoundError.new("Not Found"))
        expect(Tap).to receive(:fetch).with(tap_name).and_return(tap)

        version_install.run
      end
    end

    context "when the tap already exists" do
      let(:tap_installed) { true }

      it "skips tap creation", :aggregate_failures do
        expect(SystemCommand).to receive(:safe_system)
          .with(HOMEBREW_BREW_FILE, args: ["extract", formula, tap_name, "--version=#{version}"])
          .ordered
        expect(SystemCommand).to receive(:safe_system)
          .with(HOMEBREW_BREW_FILE, args: ["install", "#{tap_name}/#{versioned_name}"])
          .ordered

        version_install.run
      end
    end
  end
end
