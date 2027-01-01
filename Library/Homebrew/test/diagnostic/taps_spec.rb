# typed: strict
# frozen_string_literal: true

require "diagnostic"

RSpec.describe Homebrew::Diagnostic::Checks do
  subject(:checks) { described_class.new }

  describe "#check_deprecated_official_taps" do
    before do
      taps = %w[php bundle core].map { |repository| instance_double(Tap, official?: true, repository:) }
      allow(Tap).to receive(:each).and_yield(taps.fetch(0)).and_yield(taps.fetch(1)).and_yield(taps.fetch(2))
    end

    it "explains how to untap deprecated official taps" do
      ENV.delete("GITHUB_ACTIONS")

      expect(checks.check_deprecated_official_taps&.to_s).to eq <<~EOS.rstrip
        You have the following deprecated, official taps tapped:
          Homebrew/homebrew-php
          Homebrew/homebrew-bundle

        Untap them with `brew untap`.
      EOS
    end

    it "ignores the bundle tap preinstalled on GitHub Actions" do
      ENV["GITHUB_ACTIONS"] = "true"

      expect(checks.check_deprecated_official_taps&.text)
        .to eq("You have the following deprecated, official taps tapped:\n  Homebrew/homebrew-php\n")
    end
  end

  describe "#check_untrusted_taps" do
    it "still suggests trusting formulae generically when an installed keg cannot be read" do
      %w[HOMEBREW_REQUIRE_TAP_TRUST HOMEBREW_NO_REQUIRE_TAP_TRUST].each { ENV.delete(it) }
      unreadable_rack = HOMEBREW_CELLAR/"unreadable-formula"
      allow(Homebrew::Trust).to receive(:wholly_untrusted_taps)
        .and_return([instance_double(Tap, name: "thirdparty/foo")])
      allow(Formula).to receive(:racks).and_return([unreadable_rack])
      allow(Keg).to receive(:from_rack).with(unreadable_rack).and_raise(Errno::EACCES)
      allow(Cask::Caskroom).to receive(:casks).and_return([])

      expect(checks.check_untrusted_taps&.remediation&.text).to include(<<~EOS)
        Trust specific formulae, casks and commands with:
          brew trust --formula <user>/<tap>/<formula>
      EOS
    end
  end

  describe "#check_for_external_cmd_name_conflict" do
    it "ignores a conflicting brew-test-bot command on CI" do
      ENV["CI"] = "1"
      directories = [mktmpdir, mktmpdir]
      directories.each do |directory|
        command = directory/"brew-test-bot"
        FileUtils.touch command
        command.chmod 0755
      end
      allow(Commands).to receive(:tap_cmd_directories).and_return(directories)

      expect(checks.check_for_external_cmd_name_conflict).to be_nil
    end
  end

  describe "#check_for_tap_ruby_files_locations" do
    it "lists Ruby files in a tap's unused formula directories" do
      tap = Tap.fetch("homebrew", "foo")
      stray_formula = tap.path/"HomebrewFormula/stray.rb"
      [tap.path/"Formula", stray_formula.dirname].each(&:mkpath)
      FileUtils.touch [stray_formula, stray_formula.dirname/"README.md"]

      expect(checks.check_for_tap_ruby_files_locations&.to_s).to eq <<~EOS.rstrip
        Found Ruby file outside homebrew/foo tap formula directory.
        (#{tap.path}/Formula):
          #{stray_formula}
      EOS
    end
  end
end
