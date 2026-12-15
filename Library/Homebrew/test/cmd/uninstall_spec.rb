# typed: strict
# frozen_string_literal: true

require "cmd/uninstall"
require "cmd/shared_examples/args_parse"

RSpec.describe Homebrew::Cmd::UninstallCmd do
  it_behaves_like "parseable arguments"

  sig { params(tap: Tap, filename: String).returns(Pathname) }
  def copy_cask_to_tap(tap, filename = "local-caffeine.rb")
    cask_file = tap.cask_dir/filename
    cask_file.dirname.mkpath
    FileUtils.cp cask_path("local-caffeine"), cask_file
    tap.clear_cache
    cask_file
  end

  sig { params(message: Regexp, command: T.proc.returns(Process::Status)).void }
  def expect_uninstall(message, &command)
    expect(&command).to output(message).to_stdout
                                       .and not_to_output.to_stderr
                                                         .and be_a_success
  end

  context "with a cask removed from its tap and an installed formula" do
    sig { returns(Pathname) }
    let!(:appdir) do
      tap = CoreCaskTap.instance
      cask_file = copy_cask_to_tap(tap, "l/local-caffeine.rb")
      cask = Cask::CaskLoader.from_path(cask_file)
      InstallHelper.stub_cask_installation(cask)
      [cask_file, tap.cask_dir/"local-caffeine.rb"].each(&:unlink)
      tap.clear_cache
      Pathname(cask.config.appdir)
    end

    after { FileUtils.rm_rf CoreCaskTap.instance.path }

    it "uninstalls a formula and zaps a cask from a removed tap", :aggregate_failures, :cask, :integration_test do
      setup_test_formula "testball", tab_attributes: { installed_on_request: true }
      expect(HOMEBREW_CELLAR/"testball").to exist
      expect_uninstall(/Uninstalling testball/) { brew "uninstall", "--force", "testball" }
      expect(HOMEBREW_CELLAR/"testball").not_to exist

      CoreCaskTap.instance.path.cd do
        ENV.update("HOMEBREW_FORBID_PACKAGES_FROM_PATHS" => "1", "HOMEBREW_NO_INSTALL_FROM_API" => nil)
        expect_uninstall(/Zapping Cask local-caffeine/) do
          brew "uninstall", "--zap", "--cask", "local-caffeine", "HOMEBREW_CASK_OPTS" => "--appdir=#{appdir}"
        end
      end

      expect(appdir/"Caffeine.app").not_to exist
      expect(Cask::Caskroom.cask_installed?("local-caffeine")).to be(false)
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
      Cask::Cask.new("test-cask").tap { |cask| allow(cask).to receive(:installed?).and_return(true) }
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
      let(:link) { HOMEBREW_PREFIX/"bin/testball" }

      before do
        link.make_relative_symlink(write_test_file(keg/"bin/testball", ""))
        allow(Formulary).to receive(:from_rack).with(keg.rack).and_return(instance_double(Formula, pinned?: false))
      end

      it "shows what would be uninstalled without uninstalling", :aggregate_failures do
        kegs = { keg.rack => [keg] }
        options = { casks: [installed_cask], ignore_dependencies: false, named_args: cmd.args.named, dry_run: true }
        expect(Homebrew::Uninstall).to receive(:uninstall_kegs).with(kegs, **options, force: false).and_call_original
        expect(keg).to receive(:unlink).with(dry_run: true).and_call_original
        expect(keg).to receive(:uninstall).with(dry_run: true).and_call_original
        expect(Homebrew::Uninstall).to receive(:handle_unsatisfied_dependents).with(kegs, **options)
        expect(Cask::Uninstall).to receive(:check_dependent_casks).with(installed_cask, named_args: cmd.args.named)
        expect(Cask::Uninstall).to receive(:uninstall_casks)
          .with(installed_cask, verbose: false, force: false, dry_run: true)
          .and_call_original
        expect(Homebrew::Cleanup).to receive(:autoremove)
          .with(dry_run: true, removed_kegs: [keg], removed_casks: [installed_cask])

        expect { cmd.run }.to output(<<~EOS).to_stdout
          Would uninstall testball 0.1
          #{link}
          Would uninstall Cask test-cask
        EOS

        expect(keg).to exist
        expect(link).to be_a_symlink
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

      expect { cmd.run }
        .to output(error_message).to_stderr
        .and not_to_output.to_stdout

      expect(Homebrew).to have_failed
    ensure
      Homebrew.failed = false
    end

    it "does not show an uninstall plan when formulae have installed dependents", :aggregate_failures do
      cmd = described_class.new(["--dry-run", "testball"])
      allow(cmd.args.named).to receive(:to_formulae_and_casks_and_unavailable).and_return([keg])
      allow(Homebrew::Uninstall).to receive(:handle_unsatisfied_dependents) { Homebrew.failed = true }
      allow(Cask::Uninstall).to receive(:check_dependent_casks)

      expect(Homebrew::Cleanup).not_to receive(:autoremove)

      expect { cmd.run }.not_to output.to_stdout
      expect(Homebrew).to have_failed
    ensure
      Homebrew.failed = false
    end

    it "does not show an uninstalled cask unless forced", :aggregate_failures do
      cask = Cask::Cask.new("test-cask")
      allow(cask).to receive(:installed?).and_return(false)
      cmd = described_class.new(["--dry-run", "--cask", "test-cask"])
      allow(cmd.args.named).to receive(:to_formulae_and_casks_and_unavailable).and_return([cask])
      allow(Homebrew::Uninstall).to receive(:handle_unsatisfied_dependents)
      allow(Cask::Uninstall).to receive(:check_dependent_casks)

      expect(Homebrew::Cleanup).not_to receive(:autoremove)
      expect { cmd.run }
        .to output(/Cask 'test-cask' is not installed/).to_stderr
        .and not_to_output(/Would uninstall/).to_stdout
      expect(Homebrew).to have_failed
    ensure
      Homebrew.failed = false
    end

    it "does not show pinned formulae or casks unless forced", :aggregate_failures do
      formula = instance_double(Formula, pinned?: true, full_name: "testball")
      allow(Formulary).to receive(:from_rack).with(keg.rack).and_return(formula)

      allow(installed_cask).to receive(:pinned?).and_return(true)
      cmd = dry_run_command
      allow(Homebrew::Uninstall).to receive(:handle_unsatisfied_dependents)
      allow(Cask::Uninstall).to receive(:check_dependent_casks)

      expect(Cask::Uninstall).to receive(:unpin_for_removal?)
        .with(installed_cask, force: false, dry_run: true)
        .and_call_original
      expect(Homebrew::Cleanup).not_to receive(:autoremove)
      expect { cmd.run }
        .to output(/testball is pinned.*test-cask is pinned/m).to_stderr
        .and not_to_output(/Would uninstall/).to_stdout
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

    it "doesn't autoremove with `HOMEBREW_NO_AUTOREMOVE`" do
      ENV["HOMEBREW_NO_AUTOREMOVE"] = "1"
      cmd = described_class.new(["test-cask"])
      allow(cmd.args.named).to receive(:to_formulae_and_casks_and_unavailable).and_return([Cask::Cask.new("test-cask")])

      expect(Homebrew::Cleanup).not_to receive(:autoremove)

      cmd.run
    end
  end

  it "catches cask uninstall errors and sets Homebrew.failed", :aggregate_failures do
    allow(Cask::Uninstall).to receive(:uninstall_casks).and_raise(Cask::CaskError.new("test cask error"))
    allow(Cask::Uninstall).to receive(:check_dependent_casks)
    allow(Homebrew::Uninstall).to receive(:uninstall_kegs)
    allow(Homebrew::Cleanup).to receive(:autoremove)

    cask = Cask::Cask.new("test-cask")
    cmd = described_class.new(["test-cask"])
    allow(cmd.args.named).to receive(:to_formulae_and_casks_and_unavailable).and_return([cask])

    expect { cmd.run }
      .to output(/test cask error/).to_stderr

    expect(Homebrew).to have_failed
  ensure
    Homebrew.failed = false
  end

  it "untrusts uninstalled casks" do
    cask = Cask::Cask.new("test-cask")
    allow(cask).to receive(:full_name).and_return("thirdparty/foo/test-cask")
    cmd = described_class.new(["thirdparty/foo/test-cask"])
    allow(cmd.args.named).to receive(:to_formulae_and_casks_and_unavailable).and_return([cask])
    allow(Cask::Uninstall).to receive(:check_dependent_casks)
    allow(Cask::Uninstall).to receive(:uninstall_casks)
    allow(Homebrew::Uninstall).to receive(:uninstall_kegs)
    allow(Homebrew::Cleanup).to receive(:autoremove)

    expect(Homebrew::Trust).to receive(:untrust!)
      .with(:cask, "thirdparty/foo/test-cask")

    cmd.run
  end

  sig { params(tap: Tap, full_name: String).returns(Cask::Cask) }
  def install_untrusted_cask(tap, full_name)
    cask_file = copy_cask_to_tap(tap)

    Homebrew::Trust.trust!(:tap, tap)
    cask = Cask::CaskLoader.load(full_name).tap { |loaded_cask| Cask::Installer.new(loaded_cask).install }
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

  it "does not read an untrusted installed cask when uninstalling", :aggregate_failures, :cask, :trust_store do
    tap = Tap.fetch("untrusted", "tap")
    full_name = "untrusted/tap/local-caffeine"
    cask = install_untrusted_cask(tap, full_name)
    cask.installed_caskfile&.unlink
    args = ["--cask", "--force", full_name]
    stub_const("ARGV", args.dup)
    allow(Homebrew::Cleanup).to receive(:autoremove)
    expect { described_class.new(args).run }
      .to output(/Uninstalling Cask local-caffeine/).to_stdout
      .and output(/Skipping loading untrusted Cask #{full_name}; uninstalling recorded artifacts only/).to_stderr
      .and not_to_output(/untrusted .* cask evaluated/).to_stderr

    expect(Pathname(cask.config.appdir).join("Caffeine.app")).not_to exist
    expect(cask).not_to be_installed
  ensure
    FileUtils.rm_rf tap.path.parent if tap
  end

  it "reads installed JSON cask metadata when uninstalling from an untrusted tap", :aggregate_failures, :cask,
     :trust_store do
    tap = Tap.fetch("untrusted", "json")
    full_name = "untrusted/json/local-caffeine"
    cask = install_untrusted_cask(tap, full_name)
    args = ["--cask", "--force", full_name]
    stub_const("ARGV", args.dup)
    allow(Homebrew::Cleanup).to receive(:autoremove)
    expect { described_class.new(args).run }
      .to output(/Uninstalling Cask local-caffeine/).to_stdout
      .and not_to_output(/Skipping loading untrusted Cask/).to_stderr
      .and not_to_output(/untrusted .* cask evaluated/).to_stderr

    expect(Pathname(cask.config.appdir).join("Caffeine.app")).not_to exist
    expect(cask).not_to be_installed
  ensure
    FileUtils.rm_rf tap.path.parent if tap
  end
end
