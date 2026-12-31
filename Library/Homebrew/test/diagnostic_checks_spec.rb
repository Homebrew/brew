# typed: true
# frozen_string_literal: true

require "diagnostic"

RSpec.describe Homebrew::Diagnostic::Checks do
  sig { returns(Homebrew::Diagnostic::Checks) }
  subject(:checks) { described_class.new }

  specify "#append_indented_list" do
    expect([checks.append_indented_list([], "foo:\n"), checks.append_indented_list(%w[/a /b], "foo:\n")])
      .to eq(["foo:\n", "foo:\n  /a\n  /b\n"])
  end

  specify "#check_for_installed_developer_tools uses installation instructions" do
    allow(DevelopmentTools).to receive_messages(installed?: false, installation_instructions: "Install build tools.")

    expect(checks.check_for_installed_developer_tools&.to_s).to eq <<~EOS.rstrip
      No developer tools installed.

      Install build tools.
    EOS
  end

  specify "#fatal_setup_build_environment_checks only has checks on macOS", :every_os do
    expect(checks.fatal_setup_build_environment_checks.empty?).to be(!OS.mac?)
  end

  describe "#examine_git_origin" do
    let(:git) { HOMEBREW_SHIMS_PATH/"shared/git" }
    let(:repository) { GitRepository.new(mktmpdir) }
    let(:desired_origin) { "https://github.com/Homebrew/brew" }

    before { system git, "-C", repository.pathname, "init", "--quiet" }

    it "accepts a GitHub SSH origin" do
      system git, "-C", repository.pathname, "remote", "add", "origin", "git@github.com:Homebrew/brew.git"

      expect(checks.examine_git_origin(repository, desired_origin)).to be_nil
    end

    it "suggests renaming the remotes when another remote is the desired origin" do
      system git, "-C", repository.pathname, "remote", "add", "origin", "git@github.com:someone/brew.git"
      system git, "-C", repository.pathname, "remote", "add", "upstream", "git@github.com:Homebrew/brew.git"

      expect(checks.examine_git_origin(repository, desired_origin)&.to_s)
        .to include("remote rename origin fork", "remote rename upstream origin")
    end

    it "doesn't suggest renaming `origin` when only its rewritten URL is the desired origin" do
      system git, "-C", repository.pathname, "config", "url.https://github.com/Homebrew/.insteadOf", "gh:"
      system git, "-C", repository.pathname, "remote", "add", "origin", "gh:brew"

      expect(checks.examine_git_origin(repository, desired_origin)&.to_s).not_to include("remote rename")
    end

    it "rejects an origin that only matches the desired origin as a pattern" do
      system git, "-C", repository.pathname, "remote", "add", "origin", "https://githubXcom/Homebrew/brew"

      expect(checks.examine_git_origin(repository, desired_origin)).not_to be_nil
    end
  end

  context "with unwritable directories" do
    let(:modes) { {} }
    let(:caskroom) { Cask::Caskroom.path }
    let(:dirs) { [HOMEBREW_CACHE, HOMEBREW_CELLAR, HOMEBREW_REPOSITORY, HOMEBREW_LOGS, HOMEBREW_LOCKS] }

    before { skip "User is root so everything is writable." if Process.euid.zero? }

    after { modes.each { |dir, mode| dir.chmod mode } }

    def make_unwritable(dir)
      modes[dir] = dir.stat.mode & 0777
      dir.chmod 0555
    end

    specify "#check_access_directories" do
      dirs.each do |dir|
        make_unwritable(dir)
        expect(checks.check_access_directories&.to_s).to match(dir.to_s)
      end
    end

    it "provides ownership and write permission commands for unwritable directories" do
      make_unwritable(HOMEBREW_CELLAR)

      expect(checks.check_access_directories&.remediation&.commands).to eq([
        "sudo chown -R #{checks.current_user} #{HOMEBREW_CELLAR}",
        "chmod u+w #{HOMEBREW_CELLAR}",
      ])
    end

    it "explains how to fix unwritable directories" do
      make_unwritable(HOMEBREW_CELLAR)

      expect(checks.check_access_directories&.remediation&.text).to eq <<~EOS
        To fix this, run:
          sudo chown -R #{checks.current_user} #{HOMEBREW_CELLAR}
          chmod u+w #{HOMEBREW_CELLAR}
      EOS
    end

    it "explains how to create missing directories" do
      missing_dir = HOMEBREW_PREFIX/"missing"
      allow(Keg).to receive(:must_exist_directories).and_return([missing_dir])
      make_unwritable(HOMEBREW_PREFIX)

      expect(checks.check_exist_directories&.remediation&.text).to eq <<~EOS
        To fix this, run:
          sudo mkdir -p #{missing_dir}
          sudo chown -R #{checks.current_user} #{missing_dir}
      EOS
    end

    it "provides the ownership command for an unwritable Caskroom" do
      allow(GitHub::Actions).to receive(:env_set?).and_return(false)
      caskroom.mkpath
      make_unwritable(caskroom)

      expect(checks.check_cask_staging_location&.remediation&.commands)
        .to eq(["sudo chown -R #{checks.current_user} #{checks.user_tilde(caskroom.to_s)}"])
    end
  end

  it "suggests stashing uncommitted changes without deleting files" do
    path = mktmpdir
    allow(Utils).to receive(:popen_read_text).and_return("?? untracked\n")

    expect(checks.__tap_git_status("Homebrew/brew", path)&.remediation&.commands)
      .to eq(["git -C #{path} stash --include-untracked"])
  end

  specify "#check_user_path_1" do
    bin = HOMEBREW_PREFIX/"bin"
    sep = File::PATH_SEPARATOR
    # ensure /usr/bin is before HOMEBREW_PREFIX/bin in the PATH
    ENV["PATH"] = "/usr/bin#{sep}#{bin}#{sep}" + ENV.fetch("PATH").gsub(%r{(?:^|#{sep})(?:/usr/bin|#{bin})}, "")

    # ensure there's at least one file with the same name in both /usr/bin/ and
    # HOMEBREW_PREFIX/bin/
    (bin/File.basename(Dir["/usr/bin/*"].fetch(0))).mkpath

    expect(checks.check_user_path_1&.to_s).to match("/usr/bin occurs before #{HOMEBREW_PREFIX}/bin")
  end

  specify "#check_user_path_2" do
    ENV["PATH"] = ENV.fetch("PATH").gsub \
      %r{(?:^|#{File::PATH_SEPARATOR})#{HOMEBREW_PREFIX}/bin}o, ""

    expect([checks.check_user_path_1&.to_s, checks.check_user_path_2&.to_s])
      .to match([be_nil, match("Homebrew's \"bin\" was not found in your PATH.")])
  end

  describe "#check_user_path_3" do
    let(:sbin) { HOMEBREW_PREFIX/"sbin" }

    before do
      (sbin/"something").mkpath

      homebrew_path =
        "#{HOMEBREW_PREFIX}/bin#{File::PATH_SEPARATOR}" +
        ENV.fetch("HOMEBREW_PATH").gsub(/(?:^|#{Regexp.escape(File::PATH_SEPARATOR)})#{Regexp.escape(sbin)}/, "")
      stub_const("ORIGINAL_PATHS", PATH.new(homebrew_path).filter_map { |path| Pathname.new(path).expand_path })
    end

    after { FileUtils.rm_rf(sbin) }

    specify "checks the user path", :aggregate_failures do
      expect(checks.check_user_path_1&.to_s).to be_nil
      expect(checks.check_user_path_2&.to_s).to be_nil
      expect(checks.check_user_path_3&.to_s)
        .to match("Homebrew's \"sbin\" was not found in your PATH")
    end
  end

  describe "cellar symlinks" do
    let(:path) { mktmpdir }

    before do
      FileUtils.rm_r(HOMEBREW_CELLAR)

      FileUtils.ln_s path, HOMEBREW_CELLAR
    end

    after do
      HOMEBREW_CELLAR.unlink if HOMEBREW_CELLAR.symlink?
      HOMEBREW_CELLAR.mkpath
    end

    specify "#check_for_symlinked_cellar" do
      expect(checks.check_for_symlinked_cellar&.to_s).to match(path)
    end
  end

  describe "#check_for_broken_symlinks" do
    let(:bin) { HOMEBREW_PREFIX/"bin" }

    before do
      bin.mkpath
      FileUtils.touch bin/"present"
      FileUtils.ln_s "present", bin/"working"
    end

    it "lists symlinks that don't resolve" do
      FileUtils.ln_s "missing", bin/"broken"

      expect(checks.check_for_broken_symlinks&.to_s).to include("#{bin}/broken")
    end

    it "accepts symlinks that resolve" do
      expect(checks.check_for_broken_symlinks).to be_nil
    end
  end

  context "with a Git hook and a local configuration file" do
    let(:path) { mktmpdir }

    let(:hook) { path/".git/hooks/post-checkout" }

    let(:gitconfig) { path/".gitconfig" }

    before do
      stub_const("HOMEBREW_REPOSITORY", path)

      hook.dirname.mkpath
      hook.write("#!/bin/sh\n")
      gitconfig.write("[safe]\n")
    end

    specify "#check_homebrew_repository_git_hooks" do
      expect(checks.check_homebrew_repository_git_hooks&.to_s).to eq <<~EOS.rstrip
        Git hooks or a repository-local `.gitconfig` were found in your Homebrew repository.
        Homebrew does not use these, and they can break Homebrew operations.

        Paths found:
          #{hook}
          #{gitconfig}

        Remove them with:
          rm -rf "#{path}/.git/hooks" "#{path}/.gitconfig"
      EOS
    end
  end

  describe "#check_homebrew_repository_git_hooks" do
    before do
      path = mktmpdir
      stub_const("HOMEBREW_REPOSITORY", path)

      hook = path/".git/hooks/post-checkout.sample"
      hook.dirname.mkpath
      hook.write("#!/bin/sh\n")
    end

    specify "ignores sample hooks" do
      expect(checks.check_homebrew_repository_git_hooks&.to_s).to be_nil
    end
  end

  context "with two untrusted taps containing formulae and casks" do
    before do
      foo_tap = instance_double(Tap, name: "thirdparty/foo")
      bar_tap = instance_double(Tap, name: "thirdparty/bar")
      foo_rack = HOMEBREW_CELLAR/"foo-formula"
      bar_rack = HOMEBREW_CELLAR/"bar-formula"
      foo_keg = instance_double(Keg, tab: instance_double(Tab, tap: foo_tap))
      bar_keg = instance_double(Keg, tab: instance_double(Tab, tap: bar_tap))
      foo_cask = instance_double(Cask::Cask, token: "foo-cask", tab: instance_double(Cask::Tab, tap: foo_tap))
      bar_cask = instance_double(Cask::Cask, token: "bar-cask", tab: instance_double(Cask::Tab, tap: bar_tap))
      allow(Homebrew::Trust).to receive(:wholly_untrusted_taps).and_return([foo_tap, bar_tap])
      allow(Formula).to receive(:racks).and_return([foo_rack, bar_rack])
      allow(Keg).to receive(:from_rack).with(foo_rack).and_return(foo_keg)
      allow(Keg).to receive(:from_rack).with(bar_rack).and_return(bar_keg)
      allow(Cask::Caskroom).to receive(:casks).and_return([foo_cask, bar_cask])
    end

    specify "#check_untrusted_taps", :aggregate_failures do
      check_untrusted_taps = checks.check_untrusted_taps&.to_s
      expect(check_untrusted_taps).to eq <<~EOS.rstrip
        The following taps are not trusted:
          thirdparty/foo
          thirdparty/bar

        Homebrew is currently ignoring formulae, casks and commands
        from these taps because tap trust is required.
        Prefer trusting only the specific formulae, casks or commands you need.
        Trust installed formulae from these taps with:
          brew trust --formula thirdparty/bar/bar-formula
          brew trust --formula thirdparty/foo/foo-formula
        Trust installed casks from these taps with:
          brew trust --cask thirdparty/bar/bar-cask
          brew trust --cask thirdparty/foo/foo-cask
        Trust other specific commands with:
          brew trust --command <user>/<tap>/<command>
        Whole-tap trust is broader and includes all current and future formulae,
        casks and commands from the listed taps. Trust whole taps with:
          brew trust thirdparty/foo thirdparty/bar
        Untap them with:
          brew untap thirdparty/foo thirdparty/bar
        For more information, see:
          #{Formatter.url("https://docs.brew.sh/Tap-Trust")}
      EOS

      expect(check_untrusted_taps)
        .not_to include(
          "brew trust --formula <user>/<tap>/<formula>",
          "brew trust --cask <user>/<tap>/<cask>",
        )
    end
  end

  describe "#check_untrusted_taps" do
    before do
      tap = instance_double(Tap, name: "thirdparty/foo")
      allow(Homebrew::Trust).to receive(:wholly_untrusted_taps).and_return([tap])
      allow(Formula).to receive(:racks).and_return([])
      allow(Cask::Caskroom).to receive(:casks).and_return([])
    end

    specify "requires trust by default" do
      with_env(HOMEBREW_REQUIRE_TAP_TRUST: nil, HOMEBREW_NO_REQUIRE_TAP_TRUST: nil) do
        check_untrusted_taps = checks.check_untrusted_taps&.to_s
        expect(check_untrusted_taps).to eq <<~EOS.rstrip
          The following taps are not trusted:
            thirdparty/foo

          Homebrew is currently ignoring formulae, casks and commands
          from these taps because tap trust is required.
          Untap them with:
            brew untap thirdparty/foo
          Trust specific formulae, casks and commands with:
            brew trust --formula <user>/<tap>/<formula>
            brew trust --cask <user>/<tap>/<cask>
            brew trust --command <user>/<tap>/<command>
          Whole-tap trust is broader and includes all current and future formulae,
          casks and commands from the listed taps. Trust whole taps with:
            brew trust thirdparty/foo
          For more information, see:
            #{Formatter.url("https://docs.brew.sh/Tap-Trust")}
        EOS
      end
    end
  end

  specify "#check_untrusted_taps skips when tap trust is explicitly disabled", :aggregate_failures do
    allow(Homebrew::EnvConfig).to receive(:no_require_tap_trust?).and_return(true)
    expect(Homebrew::Trust).not_to receive(:wholly_untrusted_taps)

    expect(checks.check_untrusted_taps&.to_s).to be_nil
  end

  specify "#check_tmpdir" do
    ENV["TMPDIR"] = "/i/don/t/exis/t"
    expect(checks.check_tmpdir&.to_s).to match("doesn't exist")
  end

  context "with conflicting external commands" do
    before do
      path1 = mktmpdir
      path2 = mktmpdir
      [path1, path2].each do |path|
        cmd = "#{path}/brew-foo"
        FileUtils.touch cmd
        FileUtils.chmod 0755, cmd
      end

      allow(Commands).to receive(:tap_cmd_directories).and_return([path1, path2])
    end

    specify "#check_for_external_cmd_name_conflict" do
      expect(checks.check_for_external_cmd_name_conflict&.to_s).to match("brew-foo")
    end
  end

  specify "#check_homebrew_prefix" do
    allow(Homebrew).to receive(:default_prefix?).and_return(false)
    expect(checks.check_homebrew_prefix&.to_s)
      .to match("Your Homebrew's prefix is not #{Homebrew::DEFAULT_PREFIX}")
  end

  specify "#check_homebrew_prefix accepts relocatable prefixes without a finding" do
    allow(Homebrew).to receive(:default_prefix?).and_return(false)
    allow(BottleSpecification).to receive(:compatible_locations?).and_return(true)

    expect(checks.check_homebrew_prefix).to be_nil
  end

  describe "#check_deprecated_disabled" do
    let(:deprecated_formula) do
      <<~RUBY
        class Testball < Formula
          url "https://brew.sh/testball-1.0.tar.gz"
          deprecate! date: "2020-01-01", because: :unsupported
        end
      RUBY
    end

    def write_deprecated_core_formula
      formula_path = CoreTap.instance.new_formula_path("testball")
      formula_path.dirname.mkpath
      formula_path.write deprecated_formula
    end

    def install_keg_from_removed_tap(keg_path)
      keg_path.mkpath
      tab = Tab.empty
      tab.tabfile = keg_path/AbstractTab::FILENAME
      tab.tap = "gone/tap"
      tab.write
    end

    it "lists a deprecated formula that is still in its tap" do
      (HOMEBREW_CELLAR/"testball/1.0").mkpath
      write_deprecated_core_formula

      expect(checks.check_deprecated_disabled&.to_s).to match("following formulae:\n\n  testball")
    end

    context "with an outdated dependent" do
      before do
        tab = instance_double(Tab, installed_as_dependency?: true)
        keg = instance_double(Keg, tab:)
        deprecated = instance_double(Formula, deprecated?: true, disabled?: false, name: "testball",
                                              full_name: "testball", possible_names: ["testball"],
                                              installed_kegs: [], any_installed_keg: keg, runtime_dependencies: [])
        dependency = instance_double(Dependency, name: "testball")
        dependent = instance_double(Formula, deprecated?: false, disabled?: false, runtime_dependencies: [dependency],
                                             full_name: "dependent", pinned?: false, outdated?: true)
        allow(dependent).to receive(:recursive_dependencies).and_return([])
        allow(Formula).to receive(:installed).and_return([deprecated, dependent])
        allow(Homebrew::Cleanup).to receive(:autoremovable_formulae).and_return([])
      end

      it "explains when an upgrade releases a deprecated formula" do
        expect(checks.check_deprecated_disabled&.to_s).to include(
          "The following formulae are installed as dependencies:\n\n  testball",
          "To stop the listed dependents from requiring the formulae above, run:\n  " \
          "brew upgrade dependent",
        )
      end
    end

    context "when nothing requires a deprecated formula any more" do
      before do
        tab = instance_double(Tab, installed_as_dependency?: true)
        keg = instance_double(Keg, tab:)
        deprecated = instance_double(Formula, deprecated?: true, disabled?: false, name: "testball",
                                              full_name: "testball", possible_names: ["testball"],
                                              installed_kegs: [], any_installed_keg: keg, runtime_dependencies: [])
        autoremovable = formula("testball", url: "https://brew.sh/testball-1.0.tar.gz")
        allow(Formula).to receive(:installed).and_return([deprecated])
        allow(Homebrew::Cleanup).to receive(:autoremovable_formulae).with(dry_run: true).and_return([autoremovable])
      end

      it "skips it, as `brew autoremove` removes it after an uninstall or with the periodic cleanup" do
        expect(checks.check_deprecated_disabled).to be_nil
      end

      it "says to run `brew autoremove` when that is disabled" do
        ENV["HOMEBREW_NO_AUTOREMOVE"] = "1"

        expect(checks.check_deprecated_disabled&.to_s).to end_with <<~EOS.chomp
          The following formulae are installed as dependencies:

            testball

          Nothing requires testball any more. To remove it, run:
            brew autoremove
        EOS
      end
    end

    it "skips a formula removed from its tap whose keg kept a deprecated copy" do
      keg_path = HOMEBREW_CELLAR/"testball/1.0"
      (keg_path/".brew").mkpath
      (keg_path/".brew/testball.rb").write deprecated_formula
      (HOMEBREW_PREFIX/"opt/testball").make_relative_symlink(keg_path)

      expect(checks.check_deprecated_disabled).to be_nil
    end

    it "skips a deprecated formula with an older keg removed from its tap" do
      install_keg_from_removed_tap(HOMEBREW_CELLAR/"testball/1.0")
      (HOMEBREW_CELLAR/"testball/2.0").mkpath
      write_deprecated_core_formula

      expect(checks.check_deprecated_disabled).to be_nil
    end

    it "lists a deprecated formula when only a keg under its old name was removed" do
      install_keg_from_removed_tap(HOMEBREW_CELLAR/"oldball/1.0")
      (HOMEBREW_CELLAR/"testball/1.0").mkpath
      write_deprecated_core_formula
      allow(CoreTap.instance).to receive(:formula_reverse_renames).and_return("testball" => ["oldball"])

      expect(checks.check_deprecated_disabled&.to_s).to match("following formulae:\n\n  testball")
    end
  end

  specify "#check_cask_deprecated_disabled lists a cask that is also deprecated once" do
    cask = instance_double(Cask::Cask, token: "foo", deprecated?: true, disabled?: true)
    allow(Cask::Caskroom).to receive(:casks).and_return([cask])

    expect(checks.check_cask_deprecated_disabled&.affects).to eq(["foo"])
  end

  specify "#check_for_unreadable_installed_formula names an unreadable installed formula" do
    rack = HOMEBREW_CELLAR/"unreadable"
    (rack/"1.0").mkpath
    allow(Formulary).to receive(:from_rack).with(rack)
                                           .and_raise(FormulaUnreadableError.new("unreadable", RuntimeError.new))

    expect(checks.check_for_unreadable_installed_formula&.affects).to eq(["unreadable"])
  end

  describe "#check_for_unlinked_but_not_keg_only" do
    before { (HOMEBREW_CELLAR/"testball/1.0").mkpath }

    def write_core_formula(name, body = "")
      formula_path = CoreTap.instance.new_formula_path(name)
      formula_path.dirname.mkpath
      formula_path.write <<~RUBY
        class #{Formulary.class_s(name)} < Formula
          url "https://brew.sh/#{name}-1.0.tar.gz"
          #{body}
        end
      RUBY
    end

    it "asks to link a keg whose formula is available" do
      write_core_formula("testball")

      expect(checks.check_for_unlinked_but_not_keg_only&.to_s).to match("Run `brew link` on these:\n  testball")
    end

    it "skips a keg whose formula was removed" do
      expect(checks.check_for_unlinked_but_not_keg_only).to be_nil
    end

    context "when the formula conflicts with another formula" do
      before do
        write_core_formula("testball", 'conflicts_with "conflictball", because: "both install `ball`"')
        write_core_formula("conflictball")
      end

      def link_conflictball
        conflicting_keg = HOMEBREW_CELLAR/"conflictball/1.0"
        conflicting_keg.mkpath
        (HOMEBREW_LINKED_KEGS/"conflictball").make_relative_symlink(conflicting_keg)
        (HOMEBREW_PREFIX/"opt/conflictball").make_relative_symlink(conflicting_keg)
      end

      it "says `brew link` cannot be run while the conflicting formula is linked" do
        link_conflictball

        expect(checks.check_for_unlinked_but_not_keg_only&.remediation&.text).to eq <<~EOS
          `brew link` cannot be run on these while their conflicts are linked:
            testball (conflicts with conflictball)
        EOS
      end

      it "asks to link the keg while the conflicting formula is not linked" do
        expect(checks.check_for_unlinked_but_not_keg_only&.remediation&.commands).to eq(["brew link testball"])
      end

      it "asks to link the keg when the conflict is in a tap that is not installed" do
        write_core_formula("testball", 'conflicts_with "absent/tap/conflictball", because: "both install `ball`"')
        link_conflictball

        expect(checks.check_for_unlinked_but_not_keg_only&.remediation&.commands).to eq(["brew link testball"])
      end
    end
  end

  describe "deleted formula detection" do
    before do
      acme_tap = Tap.fetch("acme/tap")
      allow(acme_tap).to receive(:installed?).and_return(true)
      deleted_kegs = [
        ["hand-made", "1.0", nil],
        ["badger-tool", "1.0", Tap.fetch("badger/tap")],
        ["moved-tool", "1.0", Tap.fetch("aardvark/tap")],
        ["moved-tool", "2.0", acme_tap],
        ["gone-tool", "1.0", Tap.fetch("aardvark/tap")],
        ["terraform", "1.1.7", CoreTap.instance],
        ["half-installed", "2.0", nil],
        ["half-installed", "1.0", CoreTap.instance],
        ["php71", "1.0", Tap.fetch("homebrew/php")],
        ["openssl@1.1", "1.1.1t", CoreTap.instance],
      ].map do |name, version, tap|
        instance_double(Keg, name:, deleted_formula?: true, scheme_and_version: [0, PkgVersion.parse(version)],
                             tab: instance_double(Tab, tap:, installed_as_dependency?: false))
      end
      allow(Keg).to receive(:all).and_return([*deleted_kegs, instance_double(Keg, deleted_formula?: false)])
    end

    specify "#check_deleted_formula" do
      expect(checks.check_deleted_formula&.to_s).to eq <<~EOS.rstrip
        Some installed kegs have no formulae.
        You should find replacements for the following formulae.

        Deleted from homebrew/core:
          half-installed
          openssl@1.1
          terraform

        Deleted from homebrew/php:
          php71

        Deleted from acme/tap:
          moved-tool

        From untapped aardvark/tap:
          gone-tool

        From untapped badger/tap:
          badger-tool

        No tap recorded (possibly installed manually):
          hand-made
      EOS
    end
  end

  context "with a deleted formula that `brew autoremove` removes" do
    before do
      tab = instance_double(Tab, tap: CoreTap.instance, installed_as_dependency?: true)
      keg = instance_double(Keg, name: "deleted-dep", deleted_formula?: true,
                                 scheme_and_version: [0, PkgVersion.parse("1.0")], tab:)
      autoremovable = formula("deleted-dep", url: "https://brew.sh/deleted-dep-1.0.tar.gz")
      allow(Keg).to receive(:all).and_return([keg])
      allow(Homebrew::Cleanup).to receive(:autoremovable_formulae).with(dry_run: true).and_return([autoremovable])
    end

    it "skips the formula" do
      expect(checks.check_deleted_formula).to be_nil
    end
  end

  context "with dependents of a deleted formula" do
    before do
      tap = CoreTap.instance
      tab = instance_double(Tab, tap:, installed_as_dependency?: true)
      keg = instance_double(Keg, name: "deleted-dep", deleted_formula?: true,
                                 scheme_and_version: [0, PkgVersion.parse("1.0")], tab:)
      dependency = instance_double(Dependency, name: "deleted-dep")
      dependents = {
        "dependent-one"    => false,
        "dependent-two"    => false,
        "pinned-dependent" => true,
      }.map do |name, pinned|
        dependent = instance_double(Formula, full_name: name, pinned?: pinned, outdated?: true, disabled?: false,
                                             runtime_dependencies: [dependency])
        allow(dependent).to receive(:recursive_dependencies).and_return([])
        dependent
      end
      allow(Keg).to receive(:all).and_return([keg])
      allow(Formula).to receive(:installed).and_return(dependents)
      allow(Homebrew::Cleanup).to receive(:autoremovable_formulae).and_return([])
    end

    it "provides commands to upgrade the dependents" do
      expect(checks.check_deleted_formula&.to_s).to eq <<~EOS.rstrip
        Some installed kegs have no formulae.

        The following formulae are installed as dependencies:

        Deleted from homebrew/core:
          deleted-dep

        To stop the listed dependents from requiring the formulae above, run:
          brew unpin pinned-dependent
          brew upgrade dependent-one dependent-two pinned-dependent
      EOS
    end
  end

  specify "#check_for_unnecessary_core_tap", :aggregate_failures do
    ENV.delete("HOMEBREW_DEVELOPER")

    expect_any_instance_of(CoreTap).to receive(:installed?).and_return(true)

    expect(checks.check_for_unnecessary_core_tap&.to_s).to match("You have an unnecessary local Core tap")
  end

  specify "#check_for_unnecessary_cask_tap", :aggregate_failures do
    ENV.delete("HOMEBREW_DEVELOPER")

    expect_any_instance_of(CoreCaskTap).to receive(:installed?).and_return(true)

    expect(checks.check_for_unnecessary_cask_tap&.to_s).to match("unnecessary local Cask tap")
  end

  specify "#check_cask_corrupt_dirs" do
    allow(Cask::Caskroom).to receive(:corrupt_cask_dirs).and_return(["google-chrome", "docker-desktop"])

    expect(checks.check_cask_corrupt_dirs&.to_s).to eq <<~EOS.rstrip
      Some directories in the Caskroom do not have valid metadata.
      The following casks cannot be upgraded as-is:
        #{Cask::Caskroom.path}/google-chrome
        #{Cask::Caskroom.path}/docker-desktop

      To fix this, run:
        brew reinstall --cask --force google-chrome
        brew reinstall --cask --force docker-desktop
    EOS
  end

  describe "duplicate names", :no_api do
    let(:tap) { Tap.fetch("homebrew", "foo") }

    before { ENV.delete("HOMEBREW_TEST_BOT") }

    specify "#check_for_duplicate_formulae" do
      [CoreTap.instance.new_formula_path("testball"), tap.new_formula_path("testball")].each do |path|
        path.dirname.mkpath
        path.write <<~RUBY
          class Testball < Formula
            url "https://brew.sh/testball-1.0.tar.gz"
          end
        RUBY
      end

      expect(checks.check_for_duplicate_formulae&.to_s).to eq <<~EOS.rstrip
        The following formulae have the same name as core formulae:
          homebrew/foo/testball

        Some of these can be resolved with:
          brew untap homebrew/foo
      EOS
    end

    specify "#check_for_duplicate_casks" do
      [CoreCaskTap.instance.new_cask_path("testcask"), tap.new_cask_path("testcask")].each do |path|
        path.dirname.mkpath
        path.write <<~RUBY
          cask "testcask" do
            version "1.0"
          end
        RUBY
      end

      expect(checks.check_for_duplicate_casks&.to_s).to eq <<~EOS.rstrip
        The following casks have the same name as core casks:
          homebrew/foo/testcask

        Some of these can be resolved with:
          brew untap homebrew/foo
      EOS
    end
  end
end
