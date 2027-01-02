# typed: strict
# frozen_string_literal: true

require "diagnostic"

RSpec.describe Homebrew::Diagnostic::Checks do
  subject(:checks) { described_class.new }

  sig { params(name: String, body: String, tap: Tap).void }
  def write_formula(name, body = "", tap: CoreTap.instance)
    formula_path = tap.new_formula_path(name)
    formula_path.dirname.mkpath
    formula_path.write <<~RUBY
      class #{Formulary.class_s(name)} < Formula
        url "https://brew.sh/#{name}-1.0.tar.gz"
        #{body}
      end
    RUBY
  end

  describe "#check_for_non_prefixed_coreutils" do
    sig { returns(Formula) }
    let(:coreutils) { formula("coreutils", url: "https://brew.sh/coreutils-1.0.tar.gz") }

    before do
      allow(Formula).to receive(:[]).with("coreutils").and_return(coreutils)
      coreutils.prefix.mkpath
      FileUtils.touch coreutils.prefix/AbstractTab::FILENAME
    end

    it "reports unprefixed coreutils in the PATH" do
      stub_const("ORIGINAL_PATHS", [coreutils.opt_libexec/"gnubin"])

      expect(checks.check_for_non_prefixed_coreutils&.to_s)
        .to eq("Putting non-prefixed coreutils in your path can cause GMP builds to fail.")
    end

    it "accepts installed coreutils that are not in the PATH" do
      stub_const("ORIGINAL_PATHS", [HOMEBREW_PREFIX/"bin"])

      expect(checks.check_for_non_prefixed_coreutils).to be_nil
    end

    it "accepts an unavailable coreutils formula" do
      allow(Formula).to receive(:[]).with("coreutils").and_raise(FormulaUnavailableError.new("coreutils"))

      expect(checks.check_for_non_prefixed_coreutils).to be_nil
    end
  end

  describe "#check_for_unlinked_but_not_keg_only", :no_api do
    before do
      (HOMEBREW_CELLAR/"testball/1.0").mkpath
      write_formula("testball", 'conflicts_with "conflictball", because: "both install `ball`"')
    end

    it "asks to link a keg whose linked conflict is ambiguous between taps" do
      %w[foo bar].each { |repository| write_formula("conflictball", tap: Tap.fetch("homebrew", repository)) }
      conflicting_keg = HOMEBREW_CELLAR/"conflictball/1.0"
      conflicting_keg.mkpath
      (HOMEBREW_LINKED_KEGS/"conflictball").make_relative_symlink(conflicting_keg)
      (HOMEBREW_PREFIX/"opt/conflictball").make_relative_symlink(conflicting_keg)

      expect(checks.check_for_unlinked_but_not_keg_only&.remediation&.commands).to eq(["brew link testball"])
    end

    it "skips a keg whose formula is in an untrusted tap" do
      allow(Formulary).to receive(:from_rack).and_raise(Homebrew::UntrustedTapError)

      expect(checks.check_for_unlinked_but_not_keg_only).to be_nil
    end

    it "still lists a keg whose formula cannot be loaded" do
      allow(Formulary).to receive(:from_rack).and_raise(FormulaUnavailableError.new("testball"))

      expect(checks.check_for_unlinked_but_not_keg_only&.affects).to eq(["testball"])
    end
  end

  describe "#check_for_duplicate_formulae" do
    it "says to use full names when the taps of formulae that shadow core formulae are in use" do
      ENV.delete("HOMEBREW_TEST_BOT")
      tap = instance_double(Tap, name: "user/repo", core_tap?: false, core_cask_tap?: false, official?: false,
                                 formula_names: ["user/repo/testball"])
      allow(Tap).to receive(:installed).and_return([tap])
      allow(CoreTap.instance).to receive(:formula_names).and_return(["testball"])
      allow(Formula).to receive(:installed).and_return([instance_double(Formula, tap:)])

      expect(checks.check_for_duplicate_formulae&.to_s).to eq <<~EOS.rstrip
        The following formulae have the same name as core formulae:
          user/repo/testball

        Their taps are in use, so you must use these full names throughout Homebrew.
      EOS
    end
  end
end
