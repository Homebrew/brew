# typed: true
# frozen_string_literal: true

require "missing_formula"

RSpec.describe Homebrew::MissingFormula do
  describe "::reason" do
    subject { described_class.reason("gem") }

    it { is_expected.not_to be_nil }
  end

  describe "::disallowed_reason" do
    matcher :disallow do |name|
      match do |expected|
        expected.disallowed_reason(name)
      end
    end

    test_each(%w[
      gem pip pil macruby lzma gsutil gfortran play haskell-platform mysqldump-secure ngrok
    ]) do |token|
      it "disallows #{token}" do
        expect(described_class).to disallow(token)
      end
    end

    it("disallows Xcode", :needs_macos) { is_expected.to disallow("xcode") }

    it "points to the formulae that replace a name", :aggregate_failures, :every_os do
      expect(described_class.disallowed_reason("cargo")).to include("brew install rust")
      expect(described_class.disallowed_reason("cargo-completion")).to include("brew install rust")
      expect(described_class.disallowed_reason("uconv")).to include("brew install icu4c")
      expect(described_class.disallowed_reason("postgres")).to include("brew formulae | grep postgresql@")
    end
  end

  describe "::tap_migration_reason" do
    subject(:reason) { described_class.tap_migration_reason(formula) }

    let(:formula) { raise "each context must define `formula`" }
    let(:migration_target) { "homebrew/bar" }

    before do
      tap_path = HOMEBREW_TAP_DIRECTORY/"homebrew/homebrew-foo"
      tap_path.mkpath
      (tap_path/"tap_migrations.json").write <<~JSON
        { "migrated-formula": "#{migration_target}" }
      JSON
    end

    context "with a migrated formula" do
      let(:formula) { "migrated-formula" }

      it { is_expected.not_to be_nil }
    end

    context "with a missing formula" do
      let(:formula) { "missing-formula" }

      it { is_expected.to be_nil }
    end

    context "with a same-tap renamed formula" do
      let(:formula) { "migrated-formula" }
      let(:migration_target) { "renamed-formula" }

      specify(:aggregate_failures) do
        expect(reason).to include("brew install renamed-formula")
        expect(reason).not_to include("brew tap")
      end
    end

    context "with a formula migrated to a cask of the same name" do
      let(:formula) { "migrated-formula" }
      let(:migration_target) { "migrated-formula" }

      it "suggests installing the cask" do
        expect(reason).to eq <<~EOS
          It was migrated from a formula to a cask.
          You can install it by running:
            brew install --cask migrated-formula
        EOS
      end
    end

    context "with a formula migrated to another name in another tap" do
      let(:formula) { "migrated-formula" }
      let(:migration_target) { "homebrew/bar/renamed-formula" }

      it "suggests tapping the new tap and installing the new name" do
        expect(reason).to eq <<~EOS
          It was migrated from homebrew/foo to homebrew/bar/renamed-formula.
          You can access it again by running:
            brew tap homebrew/bar
          And then you can install it by running:
            brew install renamed-formula
        EOS
      end
    end
  end

  shared_context "with a deleted formula" do
    subject { described_class.deleted_reason(formula, silent: true) }

    let(:tap) { Tap.fetch("homebrew", "foo") }
    let(:tap_path) { tap.path }

    before do
      (tap_path/"Formula").mkpath
      (tap_path/"Formula/deleted-formula.rb").write "placeholder"
      ENV.delete "GIT_AUTHOR_DATE"
      ENV.delete "GIT_COMMITTER_DATE"

      tap_path.cd do
        system "git", "init"
        system "git", "add", "--all"
        system "git", "commit", "-m", "initial state"
        system "git", "rm", "Formula/deleted-formula.rb"
        system "git", "commit", "-m", "delete formula 'deleted-formula'"
      end
      (tap_path/"Formula").mkpath
    end
  end

  shared_examples "it detects deleted formulae" do
    context "with a deleted formula" do
      let(:formula) { "homebrew/foo/deleted-formula" }

      it { is_expected.not_to be_nil }
    end

    context "with a formula that never existed" do
      let(:formula) { "homebrew/foo/missing-formula" }

      it { is_expected.to be_nil }
    end
  end

  describe "::deleted_reason with tap metadata" do
    include_context "with a deleted formula"

    let(:tap) { Tap.fetch("thirdparty", "foo") }
    let(:formula) { "#{tap}/old-formula" }
    let(:target) { "deleted-formula" }

    after do
      FileUtils.rm_rf tap_path.parent
    end

    shared_examples "a metadata target" do
      let(:tap) { super() }
      let(:tap_path) { super() }

      it "reports the deleted target" do
        expect(described_class.deleted_reason(formula, silent: true))
          .to include("#{formula} was deleted from #{tap}", "delete formula 'deleted-formula'",
                      "^:Formula/deleted-formula.rb")
      end

      context "with shell syntax in the target" do
        let(:target) { "x;:>marker;#" }

        it "does not interpret the target as shell syntax" do
          expect { described_class.reason(formula, silent: true) }
            .not_to change { (tap_path/"marker").exist? }.from(false)
        end
      end
    end

    context "with an alias" do
      before do
        (tap_path/"notes").mkpath
        (tap_path/"notes/#{target}.rb").write "placeholder"
        tap.alias_dir.mkpath
        File.symlink "../notes/#{target}.rb", tap.alias_dir/"old-formula"
      end

      include_examples "a metadata target"
    end

    context "with a rename" do
      before do
        (tap_path/"formula_renames.json").write JSON.generate("old-formula" => target)
      end

      include_examples "a metadata target"
    end
  end

  describe "::deleted_reason" do
    include_context "with a deleted formula"

    include_examples "it detects deleted formulae"

    context "with a shallow clone of the tap" do
      let(:formula) { "homebrew/foo/deleted-formula" }

      it "warns that the tap's history is incomplete" do
        FileUtils.touch tap_path/".git/shallow"

        expect { described_class.deleted_reason(formula) }
          .to output(%r{homebrew/foo is shallow clone\. To get its complete history, run:}).to_stderr
          .and output(/Searching for a previously deleted formula/).to_stdout
      end
    end

    describe "on the core tap" do
      before do
        allow_any_instance_of(Tap).to receive(:core_tap?).and_return(true)
      end

      include_examples "it detects deleted formulae"
    end
  end

  describe "::cask_reason", :cask do
    subject(:reason) { described_class.cask_reason(formula, show_info:) }

    let(:formula) { raise "each context must define `formula`" }
    let(:show_info) { raise "each context must define `show_info`" }

    context "with a formula name that is a cask and show_info: false" do
      let(:formula) { "local-caffeine" }
      let(:show_info) { false }

      specify(:aggregate_failures) do
        expect(reason).to match(/Found a cask named "local-caffeine" instead./)
        expect(reason).to match(/Try\n  brew install --cask local-caffeine/)
      end
    end

    context "with a formula name that is a cask and show_info: true" do
      let(:formula) { "local-caffeine" }
      let(:show_info) { true }

      it do
        expect(reason)
          .to match(/Found a cask named "local-caffeine" instead.\n\n==> local-caffeine: 1.2.3 \(Cask\)\n/)
      end
    end

    context "with a formula name that is not a cask" do
      let(:formula) { "missing-formula" }
      let(:show_info) { false }

      it { is_expected.to be_nil }
    end
  end

  describe "::suggest_command", :cask do
    subject(:reason) { described_class.suggest_command(name, command) }

    let(:name) { raise "each context must define `name`" }
    let(:command) { raise "each context must define `command`" }

    test_each([[:linux, "with-depends-on-macos-bare"], [:macos, "with-depends-on-linux-bare"]]) do |os, cask|
      it "does not suggest installing #{cask} on #{os}" do
        Homebrew::SimulateSystem.with(os:) do
          expect(described_class.suggest_command(cask, "install")).to be_nil
        end
      end
    end

    context "when installing" do
      let(:name) { "local-caffeine" }
      let(:command) { "install" }

      specify(:aggregate_failures) do
        expect(reason).to match(/Found a cask named "local-caffeine" instead./)
        expect(reason).to match(/Try\n  brew install --cask local-caffeine/)
      end
    end

    shared_context "when uninstalling" do
      let(:name) { "local-caffeine" }
      let(:command) { "uninstall" }
    end

    context "when uninstalling" do
      include_context "when uninstalling"

      it { is_expected.to be_nil }
    end

    context "when uninstalling with described cask installed" do
      include_context "when uninstalling"

      before do
        allow(Cask::Caskroom).to receive(:casks).and_return(["local-caffeine"])
      end

      specify(:aggregate_failures) do
        expect(reason).to match(/Found a cask named "local-caffeine" instead./)
        expect(reason).to match(/Try\n  brew uninstall --cask local-caffeine/)
      end
    end

    context "with a command that has no cask equivalent" do
      let(:name) { "local-caffeine" }
      let(:command) { "link" }

      it { is_expected.to be_nil }
    end

    context "when getting info" do
      let(:name) { "local-caffeine" }
      let(:command) { "info" }

      specify(:aggregate_failures) do
        expect(reason).to match(/Found a cask named "local-caffeine" instead./)
        expect(reason).to match(/local-caffeine: 1.2.3/)
      end
    end
  end
end
