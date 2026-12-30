# typed: strict
# frozen_string_literal: true

require "cmd/uninstall"
require "cmd/shared_examples/args_parse"

RSpec.describe Homebrew::Cmd::UninstallCmd do
  sig { returns(Cask::Cask) }
  let(:cask) { Cask::Cask.new("test-cask") }

  it_behaves_like "parseable arguments"

  sig { params(tap: Tap, filename: String).returns(Pathname) }
  def copy_cask_to_tap(tap, filename = "local-caffeine.rb")
    cask_file = tap.cask_dir/filename
    cask_file.dirname.mkpath
    FileUtils.cp cask_path("local-caffeine"), cask_file
    tap.clear_cache
    cask_file
  end

  sig { params(message: Regexp, args: String, env: T::Hash[String, String], dir: Pathname).void }
  def expect_uninstall(message, *args, env: {}, dir: Pathname.pwd)
    expect { dir.cd { brew "uninstall", *args, env } }
      .to output(message).to_stdout.and not_to_output.to_stderr.and be_a_success
  end

  context "with a cask removed from its tap and an installed formula" do
    sig { returns(Pathname) }
    subject(:appdir) do
      cask_file = copy_cask_to_tap(cask_tap, "l/local-caffeine.rb")
      cask = Cask::CaskLoader.from_path(cask_file)
      InstallHelper.stub_cask_installation(cask)
      [cask_file, cask_tap.cask_dir/"local-caffeine.rb"].each(&:unlink)
      cask_tap.clear_cache
      Pathname(cask.config.appdir)
    end

    sig { returns(T::Hash[String, String]) }
    let(:env) do
      {
        "HOMEBREW_FORBID_PACKAGES_FROM_PATHS" => "1",
        "HOMEBREW_CASK_OPTS"                  => "--appdir=#{appdir}",
      }
    end

    sig { returns(CoreCaskTap) }
    def cask_tap = CoreCaskTap.instance

    after { FileUtils.rm_rf cask_tap.path }

    before { setup_test_formula "testball", tab_attributes: { installed_on_request: true } }

    it "uninstalls a formula and zaps a cask from a removed tap", :aggregate_failures, :cask, :integration_test do
      expect(HOMEBREW_CELLAR/"testball").to exist
      expect_uninstall(/Uninstalling testball/, "--force", "testball")
      ENV["HOMEBREW_NO_INSTALL_FROM_API"] = nil
      expect_uninstall(/Zapping Cask local-caffeine/, "--zap", "--cask", "local-caffeine", env:, dir: cask_tap.path)
      expect([
        (HOMEBREW_CELLAR/"testball").exist?,
        (appdir/"Caffeine.app").exist?,
        Cask::Caskroom.cask_installed?("local-caffeine"),
      ]).to eq([false, false, false])
    end
  end

  context "when another cask needs the cask being uninstalled", :aggregate_failures do
    sig { returns(Keg) }
    subject(:keg) { Keg.new((HOMEBREW_CELLAR/"testball/0.1").tap(&:mkpath)) }

    sig { returns(Cask::Cask) }
    let(:helper) { Cask::Cask.new("helper") { depends_on formula: "testball" } }

    before do
      app = Cask::Cask.new("app") { depends_on cask: "helper" }
      allow(Cask::Caskroom).to receive(:casks).and_return([app, helper])
    end

    test_each([true, false]) do |dry_run|
      it "still checks formula dependents and removes nothing with dry_run=#{dry_run}" do
        cmd = described_class.new([("--dry-run" if dry_run), "testball", "helper"].compact)
        allow(cmd.args.named).to receive(:to_formulae_and_casks_and_unavailable).and_return([keg, helper])

        expect(Homebrew::Uninstall).to receive(:handle_unsatisfied_dependents)
        expect { cmd.run }.to output(/Refusing to uninstall helper/).to_stderr
        expect(keg).to exist
      end
    end
  end

  context "when dry-running an uninstall" do
    sig { returns(Keg) }
    subject(:keg) do
      path = HOMEBREW_CELLAR/"testball/0.1"
      path.mkpath
      Keg.new(path).tap do |keg|
        allow(keg).to receive(:tab).and_return(instance_double(Tab, tap: nil))
      end
    end

    sig { returns(Cask::Cask) }
    let(:installed_cask) do
      cask = Cask::Cask.new("test-cask")
      allow(cask).to receive(:installed?).and_return(true)
      cask
    end

    sig { returns(Homebrew::Cmd::UninstallCmd) }
    def dry_run_command
      cmd = described_class.new(["--dry-run", "testball", "test-cask"])
      allow(cmd.args.named).to receive(:to_formulae_and_casks_and_unavailable).and_return([keg, installed_cask])
      cmd
    end

    context "with a linked formula and an installed cask" do
      sig { returns(Homebrew::Cmd::UninstallCmd) }
      subject(:cmd) { dry_run_command }

      sig { returns(Pathname) }
      def link = HOMEBREW_PREFIX/"bin/testball"

      sig { returns(T::Hash[Pathname, T::Array[Keg]]) }
      def kegs = { keg.rack => [keg] }

      sig { returns(T::Hash[Symbol, T.any(T::Boolean, T::Array[Keg], T::Array[Cask::Cask])]) }
      let(:cleanup_options) { { dry_run: true, removed_kegs: [keg], removed_casks: [installed_cask] } }

      before do
        link.make_relative_symlink(write_test_file(keg/"bin/testball", ""))
        allow(Formulary).to receive(:from_rack).with(keg.rack).and_return(instance_double(Formula, pinned?: false))

        allow(Homebrew::Uninstall).to receive(:handle_unsatisfied_dependents)
        allow(Cask::Uninstall).to receive(:check_dependent_casks)
        allow(Homebrew::Cleanup).to receive(:autoremove)
      end

      it "checks dependants without removing packages", :aggregate_failures do
        options = { casks: [installed_cask], ignore_dependencies: false, named_args: cmd.args.named, dry_run: true }
        expect(Homebrew::Uninstall).to receive(:uninstall_kegs).with(kegs, **options, force: false).and_call_original
        expect(Homebrew::Uninstall).to receive(:handle_unsatisfied_dependents).with(kegs, **options)
        expect(Cask::Uninstall).to receive(:check_dependent_casks).with(installed_cask, named_args: cmd.args.named)
        cmd.run
      end

      it "previews the formula unlink and uninstall", :aggregate_failures do
        expect(keg).to receive(:unlink).with(dry_run: true).and_call_original
        expect(keg).to receive(:uninstall).with(dry_run: true).and_call_original
        expect { cmd.run }.to output(<<~EOS).to_stdout
          Would uninstall testball 0.1
          #{link}
          Would uninstall Cask test-cask
        EOS
        expect(keg).to exist
        expect(link).to be_a_symlink
      end

      it "previews cask removal and dependency cleanup", :aggregate_failures do
        expect(Cask::Uninstall).to receive(:uninstall_casks)
          .with(installed_cask, verbose: false, force: false, dry_run: true)
          .and_call_original
        expect(Homebrew::Cleanup).to receive(:autoremove).with(**cleanup_options)
        cmd.run
      end
    end

    it "accepts the short dry-run option" do
      cmd = described_class.new(["-n", "testball"])

      expect(cmd.args.dry_run?).to be(true)
    end

    it "reports an error when the requested package does not exist", :aggregate_failures do
      cmd = described_class.new(["--dry-run", "--formula", "missing-package"])
      missing_path = Regexp.escape((HOMEBREW_CELLAR/"missing-package").to_s)
      error_message = /No such keg: #{missing_path}/

      expect { cmd.run }.to output(error_message).to_stderr.and not_to_output.to_stdout

      expect(Homebrew).to have_failed
    end

    context "when formulae have installed dependents" do
      sig { returns(Homebrew::Cmd::UninstallCmd) }
      let(:cmd) { described_class.new(["--dry-run", "testball"]) }

      before do
        allow(cmd.args.named).to receive(:to_formulae_and_casks_and_unavailable).and_return([keg])
        allow(Homebrew::Uninstall).to receive(:handle_unsatisfied_dependents) { Homebrew.failed = true }
        allow(Cask::Uninstall).to receive(:check_dependent_casks)
      end

      it "does not show an uninstall plan", :aggregate_failures do
        expect(Homebrew::Cleanup).not_to receive(:autoremove)

        expect { cmd.run }.not_to output.to_stdout
        expect(Homebrew).to have_failed
      end
    end

    context "unless forced" do
      sig { returns(Homebrew::Cmd::UninstallCmd) }
      let(:cmd) { described_class.new(["--dry-run", "--cask", "test-cask"]) }

      before do
        cask = Cask::Cask.new("test-cask")
        allow(cask).to receive(:installed?).and_return(false)

        allow(cmd.args.named).to receive(:to_formulae_and_casks_and_unavailable).and_return([cask])
        allow(Homebrew::Uninstall).to receive(:handle_unsatisfied_dependents)
        allow(Cask::Uninstall).to receive(:check_dependent_casks)
      end

      it "does not show an uninstalled cask", :aggregate_failures do
        expect(Homebrew::Cleanup).not_to receive(:autoremove)
        expect { cmd.run }
          .to output(/Cask 'test-cask' is not installed/).to_stderr.and not_to_output(/Would uninstall/).to_stdout
        expect(Homebrew).to have_failed
      end
    end

    context "with pinned formulae and casks" do
      sig { returns(Homebrew::Cmd::UninstallCmd) }
      let(:cmd) { dry_run_command }

      before do
        formula = instance_double(Formula, pinned?: true, full_name: "testball")
        allow(Formulary).to receive(:from_rack).with(keg.rack).and_return(formula)

        allow(installed_cask).to receive(:pinned?).and_return(true)
        allow(Homebrew::Uninstall).to receive(:handle_unsatisfied_dependents)
        allow(Cask::Uninstall).to receive(:check_dependent_casks)
      end

      it "does not list them unless forced", :aggregate_failures do
        expect(Cask::Uninstall).to receive(:unpin_for_removal?).with(installed_cask, force: false, dry_run: true)
                                                               .and_call_original
        expect(Homebrew::Cleanup).not_to receive(:autoremove)
        pinned = output(/testball is pinned.*test-cask is pinned/m).to_stderr
        expect { cmd.run }.to pinned.and not_to_output(/Would uninstall/).to_stdout
      end

      it "fails", :aggregate_failures do
        expect { cmd.run }.to output(/is pinned/).to_stderr
        expect(Homebrew).to have_failed
      end

      it "previews the remaining packages before failing", :aggregate_failures do
        allow(installed_cask).to receive(:pinned?).and_return(false)
        allow(Homebrew::Cleanup).to receive(:autoremove)
        expect { cmd.run }.to output(/Would uninstall Cask test-cask/).to_stdout.and output(/is pinned/).to_stderr
        expect(Homebrew).to have_failed
      end
    end
  end

  context "when uninstalling a cask" do
    before do
      allow(Cask::Uninstall).to receive(:uninstall_casks)
      allow(Cask::Uninstall).to receive(:check_dependent_casks)
      allow(Homebrew::Uninstall).to receive(:uninstall_kegs)
    end

    it "autoremoves by default" do
      cmd = described_class.new(["test-cask"])
      allow(cmd.args.named).to receive(:to_formulae_and_casks_and_unavailable).and_return([Cask::Cask.new("test-cask")])

      expect(Homebrew::Cleanup).to receive(:autoremove)

      cmd.run
    end

    it "autoremoves before failing for a skipped cask", :aggregate_failures do
      cmd = described_class.new(["test-cask"])
      allow(cmd.args.named).to receive(:to_formulae_and_casks_and_unavailable).and_return([cask])
      expect(Homebrew::Cleanup).to receive(:autoremove) { expect(Homebrew).not_to have_failed }
      cmd.run
      expect(Homebrew).to have_failed
    end

    it "warns that `HOMEBREW_AUTOREMOVE` is no longer needed" do
      ENV["HOMEBREW_AUTOREMOVE"] = "1"
      cmd = described_class.new(["test-cask"])
      allow(cmd.args.named).to receive(:to_formulae_and_casks_and_unavailable).and_return([cask])
      allow(Homebrew::Cleanup).to receive(:autoremove)

      expect { cmd.run }.to output(<<~EOS).to_stderr
        Warning: Homebrew removes unused dependencies by default. You can unset `HOMEBREW_AUTOREMOVE`.
        To keep unused dependencies, set `HOMEBREW_NO_AUTOREMOVE=1`.
      EOS
    end

    it "doesn't autoremove with `HOMEBREW_NO_AUTOREMOVE`" do
      ENV["HOMEBREW_NO_AUTOREMOVE"] = "1"
      cmd = described_class.new(["test-cask"])
      allow(cmd.args.named).to receive(:to_formulae_and_casks_and_unavailable).and_return([Cask::Cask.new("test-cask")])

      expect(Homebrew::Cleanup).not_to receive(:autoremove)

      cmd.run
    end
  end

  context "when zapping casks that are not installed" do
    sig { params(args: String).returns(Homebrew::Cmd::UninstallCmd) }
    def zap_command(*args)
      cmd = described_class.new(["--zap", *args])
      casks = cmd.args.named.map { |token| Cask::Cask.new(token) }
      allow(cmd.args.named).to receive(:to_formulae_and_casks_and_unavailable).and_return(casks)
      cmd
    end

    before do
      allow(Cask::Uninstall).to receive(:check_dependent_casks)
      allow(Homebrew::Cleanup).to receive(:autoremove)
    end

    it "reports each of them when previewing" do
      expect { zap_command("--dry-run", "one", "two").run }
        .to output("Error: Cask 'one' is not installed.\nError: Cask 'two' is not installed.\n").to_stderr
    end

    it "reports a single failure" do
      expect { zap_command("one").run }.to output("Error: Cask 'one' is not installed.\n").to_stderr
    end

    it "reports several failures together" do
      expect { zap_command("one", "two").run }.to output(<<~EOS).to_stderr
        Error: Problems with multiple casks:
        Cask 'one' is not installed.
        Cask 'two' is not installed.
      EOS
    end
  end

  context "when cask uninstall fails" do
    before do
      allow(Cask::Uninstall).to receive(:uninstall_casks).and_raise(Cask::CaskError.new("test cask error"))
      allow(Cask::Uninstall).to receive(:check_dependent_casks)
      allow(Homebrew::Uninstall).to receive(:uninstall_kegs)
      allow(Homebrew::Cleanup).to receive(:autoremove)
    end

    it "catches the error and sets Homebrew.failed", :aggregate_failures do
      cmd = described_class.new(["test-cask"])
      allow(cmd.args.named).to receive(:to_formulae_and_casks_and_unavailable).and_return([cask])

      expect { cmd.run }.to output(/test cask error/).to_stderr

      expect(Homebrew).to have_failed
    end
  end

  context "with uninstalled casks" do
    sig { returns(Homebrew::Cmd::UninstallCmd) }
    let(:cmd) { described_class.new(["thirdparty/foo/test-cask"]) }

    before do
      allow(cask).to receive(:full_name).and_return("thirdparty/foo/test-cask")

      allow(cmd.args.named).to receive(:to_formulae_and_casks_and_unavailable).and_return([cask])
      allow(Cask::Uninstall).to receive(:check_dependent_casks)
      allow(Cask::Uninstall).to receive(:uninstall_casks)
      allow(Homebrew::Uninstall).to receive(:uninstall_kegs)
      allow(Homebrew::Cleanup).to receive(:autoremove)
    end

    it "removes their trust entries" do
      expect(Homebrew::Trust).to receive(:untrust!).with(:cask, "thirdparty/foo/test-cask")

      cmd.run
    end
  end

  sig { params(tap: Tap, full_name: String).returns(Cask::Cask) }
  def install_untrusted_cask(tap, full_name)
    cask_file = copy_cask_to_tap(tap)

    Homebrew::Trust.trust!(:tap, tap)
    cask = Cask::CaskLoader.load(full_name)
    Cask::Installer.new(cask).install
    Homebrew::Trust.untrust!(:tap, tap.name)
    cask_file.write <<~RUBY
      raise "untrusted tap cask evaluated"
    RUBY
    (installed_caskfile = cask.installed_caskfile) || raise("Missing installed caskfile")
    (installed_caskfile.dirname/"local-caffeine.rb").write <<~RUBY
      raise "untrusted installed cask evaluated"
    RUBY
    cask
  end

  sig { params(cask: Cask::Cask).void }
  def expect_cask_removed(cask)
    expect(Pathname(cask.config.appdir).join("Caffeine.app")).not_to exist
    expect(cask).not_to be_installed
  end

  context "without a trusted cask definition" do
    sig { returns(Tap) }
    subject(:tap) { Tap.fetch("untrusted", "tap") }

    sig { returns(String) }
    def full_name = "untrusted/tap/local-caffeine"

    sig { returns(Cask::Cask) }
    let(:cask) { install_untrusted_cask(tap, full_name) }

    sig { returns(T::Array[String]) }
    def args = ["--cask", "--force", full_name]

    before do
      cask.installed_caskfile&.unlink
      stub_const("ARGV", args.dup)
      allow(Homebrew::Cleanup).to receive(:autoremove)
    end

    after { FileUtils.rm_rf tap.path.parent if tap }

    it "uninstalls the cask without evaluating untrusted Ruby", :aggregate_failures, :cask, :trust_store do
      expect { described_class.new(args).run }
        .to output(/Uninstalling Cask local-caffeine/).to_stdout
        .and output(/Skipping loading untrusted Cask #{full_name}; uninstalling recorded artifacts only/).to_stderr
        .and not_to_output(/untrusted .* cask evaluated/).to_stderr
      expect_cask_removed(cask)
    end
  end

  context "with installed JSON cask metadata from an untrusted tap" do
    sig { returns(Tap) }
    subject(:tap) { Tap.fetch("untrusted", "json") }

    sig { returns(String) }
    def full_name = "untrusted/json/local-caffeine"

    sig { returns(Cask::Cask) }
    let(:cask) { install_untrusted_cask(tap, full_name) }

    sig { returns(T::Array[String]) }
    def args = ["--cask", "--force", full_name]

    before do
      cask
      stub_const("ARGV", args.dup)
      allow(Homebrew::Cleanup).to receive(:autoremove)
    end

    after { FileUtils.rm_rf tap.path.parent if tap }

    it "uninstalls the cask without evaluating untrusted Ruby", :aggregate_failures, :cask,
       :trust_store do
      expect { described_class.new(args).run }
        .to output(/Uninstalling Cask local-caffeine/).to_stdout
        .and not_to_output(/Skipping loading untrusted Cask/).to_stderr
        .and not_to_output(/untrusted .* cask evaluated/).to_stderr
      expect_cask_removed(cask)
    end
  end
end
