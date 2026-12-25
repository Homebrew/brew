# typed: true
# frozen_string_literal: true

require "cask/list"

RSpec.describe Cask::List, :cask do
  it "lists the installed Casks in a pretty fashion" do
    casks = %w[local-caffeine local-transmission].map { |c| Cask::CaskLoader.load(c) }

    casks.each { |c| InstallHelper.install_with_caskfile(c) }

    expect do
      described_class.list_casks
    end.to output(<<~EOS).to_stdout
      local-caffeine
      local-transmission
    EOS
  end

  describe ".list_casks" do
    before do
      ENV["HOMEBREW_USER_CONFIG_HOME"] = mktmpdir.to_s
      Homebrew::Trust.trust!(:tap, "third-party/tap")
      casks = %w[
        local-caffeine
        third-party/tap/third-party-cask
        local-transmission
      ].map { |c| Cask::CaskLoader.load(c) }

      casks.each { |c| InstallHelper.install_with_caskfile(c) }
    end

    it "lists oneline" do
      expect do
        described_class.list_casks(one: true)
      end.to output(<<~EOS).to_stdout
        local-caffeine
        local-transmission
        third-party-cask
      EOS
    end
  end

  context "with installed casks" do
    before do
      ENV["HOMEBREW_USER_CONFIG_HOME"] = mktmpdir.to_s
      Homebrew::Trust.trust!(:tap, "third-party/tap")
      casks = %w[
        local-caffeine
        third-party/tap/third-party-cask
        local-transmission
      ].map { |c| Cask::CaskLoader.load(c) }

      casks.each { |c| InstallHelper.install_with_caskfile(c) }
    end

    it "lists full names" do
      expect do
        described_class.list_casks(full_name: true)
      end.to output(<<~EOS).to_stdout
        local-caffeine
        local-transmission
        third-party/tap/third-party-cask
      EOS
    end
  end

  describe "lists versions" do
    let(:casks) do
      [
        "local-caffeine",
        "local-transmission",
      ].map { |token| Cask::CaskLoader.load(token) }
    end
    let(:expected_output) do
      <<~EOS
        local-caffeine 1.2.3
        local-transmission 2.61
      EOS
    end

    before do
      casks.each do |cask|
        InstallHelper.install_with_caskfile(cask)
      end
    end

    it "of all installed Casks" do
      expect do
        described_class.list_casks(versions: true)
      end.to output(expected_output).to_stdout
    end

    it "of given Casks" do
      expect do
        described_class.list_casks(*casks, versions: true)
      end.to output(expected_output).to_stdout
    end
  end

  describe "given a set of installed Casks" do
    let(:caffeine) { Cask::CaskLoader.from_path(cask_path("local-caffeine")) }
    let(:transmission) { Cask::CaskLoader.from_path(cask_path("local-transmission-zip")) }
    let(:casks) { [caffeine, transmission] }

    let(:transmission_app) { Pathname(transmission.config.appdir).join("Transmission.app") }

    before do
      casks.each { InstallHelper.install_without_artifacts_with_caskfile(it) }

      transmission.artifacts.grep(Cask::Artifact::App).each do |artifact|
        artifact.install_phase(command: NeverSudoSystemCommand, force: false)
      end
    end

    it "lists the installed files for those Casks" do
      transmission_size = Pathname(transmission.config.appdir).join("Transmission.app").abv
      caffeine_app = Pathname(caffeine.config.appdir).join("Caffeine.app")
      expect do
        described_class.list_casks(transmission, caffeine)
      end.to output(<<~EOS).to_stdout
        ==> App
        #{transmission_app} (#{transmission_size})
        ==> App
        Missing App: #{caffeine_app}
      EOS
    end

    it "warns about a Cask whose installed caskfile cannot be loaded" do
      expect { described_class.list_casks(Cask::Cask.new("local-caffeine")) }
        .to output(/Cask 'local-caffeine' is unreadable: try reinstalling it/).to_stderr
    end
  end

  describe "TAP_AND_NAME_COMPARISON" do
    test_each([%w[a b], %w[a/z/z b/z/z], %w[z/a/z z/b/z], %w[z/z/a z/z/b], %w[z a/z/z]]) do |sorted|
      it "keeps #{sorted.inspect} in order" do
        expect(sorted.sort(&Cask::List::TAP_AND_NAME_COMPARISON)).to eq(sorted)
      end

      it "sorts #{sorted.reverse.inspect} with untapped names first" do
        expect(sorted.reverse.sort(&Cask::List::TAP_AND_NAME_COMPARISON)).to eq(sorted)
      end
    end
  end
end
