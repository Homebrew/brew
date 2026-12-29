# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "cmd/unlink"

RSpec.describe Homebrew::Cmd::UnlinkCmd do
  sig { returns(Cask::Cask) }
  subject(:cask) { Cask::CaskLoader.from_path(cask_path("with-binary")) }

  sig { returns(Homebrew::Cmd::UnlinkCmd) }
  let(:cmd) { described_class.new(["--cask", "with-binary"]) }

  it_behaves_like "parseable arguments"

  context "with symlinked artifacts" do
    sig { returns(Pathname) }
    let(:binary) { cask.config.binarydir/"binary" }

    before do
      InstallHelper.install_without_artifacts_with_caskfile(cask)

      binary.dirname.mkpath
      binary.make_symlink(cask.staged_path/"binary")
    end

    it "unlinks the cask's artifacts", :aggregate_failures, :cask do
      allow(cmd.args.named).to receive(:to_kegs_to_casks).and_return([[], [cask]])

      expect { cmd.run }.to output(/Unlinking Binary/).to_stdout
      expect(binary).not_to be_a_symlink
    end
  end

  context "with symlinks the cask no longer owns" do
    sig { returns(Pathname) }
    let(:binary) { cask.config.binarydir/"binary" }

    before do
      InstallHelper.install_without_artifacts_with_caskfile(cask)

      binary.dirname.mkpath
      binary.make_symlink(cask.staged_path/"other")
    end

    it "leaves them alone", :aggregate_failures, :cask do
      allow(cmd.args.named).to receive(:to_kegs_to_casks).and_return([[], [cask]])

      expect { cmd.run }.not_to output.to_stdout
      expect(binary).to be_a_symlink
    end
  end

  it "fails for a cask whose installed caskfile cannot be loaded", :cask, :no_api do
    InstallHelper.stub_cask_installation(cask)
    cask.installed_caskfile&.write("not json")

    expect { cmd.run }.to raise_error(Cask::CaskUnreadableError, /try reinstalling it/)
  end

  it "lists the links a dry run would remove for a formula", :aggregate_failures do
    keg = Keg.new((HOMEBREW_CELLAR/"testball/0.1").tap(&:mkpath))
    link = HOMEBREW_PREFIX/"bin/testball"
    link.make_relative_symlink(write_test_file(keg/"bin/testball", ""))
    dry_run = described_class.new(["--dry-run", "testball"])
    allow(dry_run.args.named).to receive(:to_kegs_to_casks).and_return([[keg], []])

    expect { dry_run.run }.to output("Would remove:\n#{link}\n").to_stdout
    expect(link).to be_a_symlink
  end

  context "with a linked formula" do
    before do
      setup_test_formula "testball", tab_attributes: { installed_on_request: true }
      formula_prefix = Formula["testball"].prefix
      (formula_prefix/"bin").mkpath
      (formula_prefix/"bin/test").write "test"
      (HOMEBREW_PREFIX/"bin").mkpath
      (HOMEBREW_PREFIX/"bin/test").make_relative_symlink(formula_prefix/"bin/test")
      HOMEBREW_LINKED_KEGS.mkpath
      (HOMEBREW_LINKED_KEGS/"testball").make_relative_symlink(formula_prefix)
    end

    it "unlinks the formula", :integration_test do
      expect { brew "unlink", "testball" }
        .to output(/Unlinking /).to_stdout.and not_to_output.to_stderr.and be_a_success
    end
  end
end
