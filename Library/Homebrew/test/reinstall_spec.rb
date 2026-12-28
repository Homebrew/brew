# typed: strict
# frozen_string_literal: true

require "reinstall"
require "test/support/fixtures/testball"

RSpec.describe Homebrew::Reinstall do
  describe ".build_install_context" do
    it "leaves the current keg in place until reinstalling", :aggregate_failures, :integration_test do
      setup_test_formula "testball", tab_attributes: { installed_on_request: true }
      formula = Formula["testball"]
      keg = Keg.new(formula.prefix)
      keg.link

      context = described_class.build_install_context(formula, flags: [])

      expect(context.keg&.to_s).to eq(keg.to_s)
      expect(context.link_keg).to be(true)
      expect(formula.prefix).to exist
      expect(formula.opt_prefix).to be_a_directory
      expect(Pathname.new("#{keg}.reinstall")).not_to exist
    end

    it "keeps an unlinked keg unlinked" do
      formula = Testball.new
      formula.prefix.mkpath
      Keg.new(formula.prefix).optlink

      context = described_class.build_install_context(formula, flags: [])

      expect(context.formula_installer.link_keg).to be(false)
    end
  end

  describe ".reinstall_formula" do
    context "when reinstalling the same version from source" do
      sig { returns(Testball) }
      let(:test_formula) { Testball.new }

      before do
        ENV["HOMEBREW_NO_INSTALL_FROM_API"] = "1"

        test_formula.prefix.mkpath
        tab = Tab.create(test_formula)
        tab.homebrew_version = "1.0.0"
        tab.built_on = { "os_version" => "macOS 10.15" }
        tab.poured_from_bottle = true
        tab.installed_on_request = true
        tab.write

        context = described_class.build_install_context(test_formula,
                                                        flags:                      [],
                                                        build_from_source_formulae: [test_formula.full_name])
        context.formula_installer.fetch

        described_class.reinstall_formula(context)
      end

      it "preserves new build metadata" do
        expect(JSON.parse((test_formula.prefix/AbstractTab::FILENAME).read)).to include(
          "homebrew_version"     => HOMEBREW_VERSION,
          "built_on"             => DevelopmentTools.build_system_info,
          "poured_from_bottle"   => false,
          "installed_on_request" => true,
        )
      end
    end

    context "when reinstalling fails" do
      sig { returns(Formula) }
      subject(:test_formula) { Formula["testball"] }

      sig { returns(Keg) }
      let(:keg) { Keg.new(test_formula.prefix) }

      before do
        setup_test_formula "testball", tab_attributes: { installed_on_request: true }

        (keg/"bin").mkpath
        (keg/"bin/test").write("current")
        keg.link
      end

      it "restores and relinks a backup keg", :aggregate_failures, :integration_test do
        context = described_class.build_install_context(test_formula, flags: [])
        allow(context.formula_installer).to receive(:install).and_raise(RuntimeError, "boom")

        expect { described_class.reinstall_formula(context) }.to raise_error(RuntimeError, "boom")

        expect((keg/"bin/test").read).to eq("current")
        expect(keg.linked?).to be(true)
      end
    end

    it "keeps the new keg without a backup when post-install is interrupted", :aggregate_failures do
      test_formula = Testball.new
      prefix = test_formula.prefix
      (prefix/"old").mkpath
      Keg.new(prefix).link
      context = described_class.build_install_context(test_formula, flags: [])
      allow(test_formula).to receive(:post_install_defined?).and_return(true)
      allow(context.formula_installer).to receive(:install) { (prefix/"new").mkpath }
      allow(context.formula_installer).to receive(:post_install).and_raise(Interrupt)

      expect { described_class.reinstall_formula(context) }.to raise_error(Interrupt)
      expect(test_formula.rack.glob("*/{old,new}")).to eq([prefix/"new"])
    end

    context "when reinstall was already attempted" do
      sig { returns(Formula) }
      subject(:test_formula) { Formula["testball"] }

      sig { returns(Keg) }
      let(:keg) { Keg.new(test_formula.prefix) }

      before do
        setup_test_formula "testball", tab_attributes: { installed_on_request: true }

        (keg/"bin").mkpath
        (keg/"bin/test").write("current")
        keg.link

        FormulaInstaller.attempted << test_formula
        context = described_class.build_install_context(test_formula, flags: [])

        described_class.reinstall_formula(context)
      end

      after { FormulaInstaller.attempted.clear }

      it "does not back up the keg", :aggregate_failures, :integration_test do
        expect((keg/"bin/test").read).to eq("current")
        expect(keg.linked?).to be(true)
        expect(Pathname.new("#{keg}.reinstall")).not_to exist
      end
    end
  end

  describe ".backup" do
    sig { returns(Pathname) }
    subject(:keg_path) { HOMEBREW_CELLAR/"testball/0.1" }

    sig { returns(Keg) }
    let(:keg) { Keg.new(keg_path) }

    sig { returns(Pathname) }
    def backup = Pathname.new("#{keg}.reinstall")

    before do
      (keg_path/"bin").mkpath

      (keg_path/"bin/test").write("current")
      (backup/"bin").mkpath
      (backup/"bin/test").write("stale")

      described_class.backup(keg)
    end

    it "removes a stale reinstall backup keg", :aggregate_failures do
      expect(keg_path).not_to exist
      expect(backup/"bin/test").to exist
      expect((backup/"bin/test").read).to eq("current")
    end
  end
end
