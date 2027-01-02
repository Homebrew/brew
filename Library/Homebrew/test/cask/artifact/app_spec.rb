# typed: true
# frozen_string_literal: true

RSpec.describe Cask::Artifact::App, :cask do
  sig { returns(Cask::Artifact::App) }
  subject(:app) { cask.artifacts.find { |a| a.is_a?(described_class) } }

  def install_options = { adopt: false, force: false, auto_updates: false }
  let(:cask) { Cask::CaskLoader.from_path(cask_path("local-caffeine")) }
  let(:setup_cask) { InstallHelper.install_without_artifacts(cask) }

  def install_phase = app.install_phase(command:, **install_options)

  def command = NeverSudoSystemCommand

  def source_path = cask.staged_path.join("Caffeine.app")
  sig { returns(Pathname) }
  def target_path = Pathname(cask.config.appdir).join("Caffeine.app")

  before do
    setup_cask
    allow(command).to receive(:run).and_call_original
    allow(SystemCommand).to receive(:run).and_call_original
    allow(SystemCommand).to receive(:run).with("chgrp", any_args)
                                         .and_return(instance_double(SystemCommand::Result, success?: true))
  end

  def create_broken_target_symlink
    deleted_path = cask.staged_path.join("Deleted.app")
    deleted_path.mkdir
    File.symlink(deleted_path, target_path)
    deleted_path.rmdir
  end

  describe "#move_action" do
    let(:setup_cask) { nil }

    it "only selects adoption for an existing app, even before staging", :aggregate_failures do
      expect(app.move_action(adopt: true)).to eq(:move)
      target_path.mkpath
      expect(app.move_action(adopt: true)).to eq(:adopt)
    end
  end

  describe "install_phase" do
    it "installs the given app using the proper target directory", :aggregate_failures do
      expect(Sandbox).not_to receive(:use_for?)
      install_phase

      expect(target_path).to be_a_directory
      expect(source_path).to be_a_symlink
    end

    it "removes group and other write permissions from apps" do
      modes = {
        "."                       => 0777,
        "Contents"                => 0770,
        "Contents/MacOS/Caffeine" => 0777,
        "Contents/Info.plist"     => 0666,
        "Contents/PkgInfo"        => 0440,
      }
      modes.each { |path, mode| (source_path/path).chmod(mode) }

      install_phase

      expect(modes.keys.map { |path| (target_path/path).stat.mode & 0777 }).to eq([0755, 0755, 0755, 0644, 0444])
    end

    test_each(%w[admin root]) do |group|
      it "changes the group recursively to the platform default of #{group}" do
        allow(Cask::Caskroom).to receive(:expected_caskroom_group).and_return(group)

        expect(command).to receive(:run)
          .with("chgrp", args: ["-hR", group, target_path],
                         sudo: nil, must_succeed: true, print_stderr: true)

        install_phase
      end
    end

    it "tries changing the app group in the home directory without sudo" do
      allow(Cask::Caskroom).to receive(:expected_caskroom_group).and_return("admin")
      allow(Dir).to receive(:home).and_return(target_path.parent.to_s)
      expect(command).to receive(:run)
        .with("chgrp", args: ["-hR", "admin", target_path],
                       sudo: false, must_succeed: false, print_stderr: false)

      install_phase
    end

    test_each_hash({
      "/Applications/Caffeine.app"            => [0755, 0644],
      "/Applications/Tools/Caffeine.app"      => [0755, 0644],
      "/Caffeine.app"                         => [0755, 0644],
      "/custom-apps/Caffeine.app"             => [0700, 0600],
      "#{Dir.home}/Applications/Caffeine.app" => [0700, 0600],
    }) do |path, modes|
      it "sets permissions for #{path}" do
        allow(app.target).to receive_messages(ascend: Pathname(path).ascend, parent: Pathname(path).parent)
        source_path.chmod(0722)
        (source_path/"Contents/Info.plist").chmod(0622)

        install_phase

        expect([target_path, target_path/"Contents/Info.plist"].map { it.stat.mode & 0777 }).to eq(modes)
      end
    end

    describe "when app is in a subdirectory" do
      let(:cask) do
        Cask::Cask.new("subdir") do
          url "file://#{TEST_FIXTURE_DIR}/cask/caffeine.zip"
          homepage "https://brew.sh/local-caffeine"
          version "1.2.3"
          sha256 "67cdb8a02803ef37fdbf7e0be205863172e41a561ca446cd84f0d7ab35a99d94"
          app "subdir/Caffeine.app"
        end
      end

      it "installs the given app using the proper target directory" do
        appsubdir = cask.staged_path.join("subdir").tap(&:mkpath)
        FileUtils.mv(source_path, appsubdir)

        install_phase

        expect([target_path, appsubdir.join("Caffeine.app")]).to match([be_a_directory, be_a_symlink])
      end
    end

    it "only uses apps when they are specified", :aggregate_failures do
      staged_app_copy = source_path.sub("Caffeine.app", "Caffeine Deluxe.app")
      FileUtils.cp_r source_path, staged_app_copy

      install_phase

      expect(target_path).to be_a_directory
      expect(source_path).to be_a_symlink

      expect(Pathname(cask.config.appdir).join("Caffeine Deluxe.app")).not_to exist
      expect(cask.staged_path.join("Caffeine Deluxe.app")).to exist
    end

    describe "when the target is a broken symlink" do
      before { create_broken_target_symlink }

      it "leaves the target alone", :aggregate_failures do
        expect { install_phase }.to raise_error(
          Cask::CaskError, "It seems there is already an App at '#{target_path}'."
        )
        expect(target_path).to be_a_symlink
      end
    end

    context "when forcing installation over a broken symlink" do
      before { create_broken_target_symlink }

      let(:install_options) { super().merge(force: true) }

      it "overwrites the existing app", :aggregate_failures, :every_os do
        stdout = <<~EOS
          ==> Removing App '#{target_path}'
          ==> Moving App 'Caffeine.app' to '#{target_path}'
        EOS

        stderr = <<~EOS
          Warning: It seems there is already an App at '#{target_path}'; overwriting.
        EOS

        expect { install_phase }
          .to output(stdout).to_stdout
          .and output(stderr).to_stderr

        expect(source_path).to be_a_symlink
        expect(target_path).to be_a_directory

        contents_path = target_path.join("Contents/Info.plist")
        expect(contents_path).to exist
      end
    end

    context "when source doesn't exist" do
      let(:setup_cask) { cask.staged_path.mkpath }

      it "gives a warning if the source doesn't exist" do
        message = "It seems the App source '#{source_path}' is not there."

        expect { install_phase }.to raise_error(Cask::CaskError, message)
      end
    end
  end

  describe "install_phase with postflight script permissions", :aggregate_failures do
    subject(:cask) do
      Cask::Cask.new("with-script-permissions") do
        version "1.2.3"
        sha256 :no_check
        url "file://#{TEST_FIXTURE_DIR}/cask/caffeine.zip"
        app "caffeine_darwin", target: "Renamed App.app"
      end
    end

    let(:prepared_steps) { [] }

    let(:run_options) { hash_including(args: ["1.2.3"], sudo: true) }

    let(:success) { instance_double(SystemCommand::Result, success?: true) }

    def outside = cask.staged_path/"outside/installer.sh"
    def target_path = cask.config.appdir/"Renamed App.app"
    def source_path = cask.staged_path/"caffeine_darwin"

    before do
      FileUtils.mv(cask.staged_path/"Caffeine.app", source_path)
      %w[installer.sh uninstaller.sh].each do |name|
        (source_path/name).write "#!/bin/sh\n"
        (source_path/name).chmod 0644
      end
      allow(Sandbox).to receive(:avoid_nested_sandboxing?).and_return(false)
      if RSpec.current_example&.metadata&.fetch(:real_sandbox, false)
        skip "Sandbox is not available." unless Sandbox.available?
        skip "Nested sandboxing is not supported." if Sandbox.nested_sandbox?

        (HOMEBREW_PREFIX/"bin").mkpath
        FileUtils.touch HOMEBREW_PREFIX/"bin/brew"
      else
        sandbox = instance_double(Sandbox).as_null_object
        allow(Sandbox).to receive_messages(available?: true, new: sandbox)
        allow(Sandbox).to receive(:with_preserved_brew_file).and_yield
        allow(sandbox).to receive(:run) do |*args, **options|
          prepared_steps.concat(JSON.parse(File.binread(args.fetch(-2))).fetch("steps"))
          Utils.safe_fork(child_message_handler: options[:child_message_handler]) { exec(*args.map(&:to_s)) }
        end
      end
    end

    sig { params(block: T.proc.bind(Homebrew::InstallSteps::DSL).void).returns(Cask::Artifact::PostflightSteps) }
    def add_postflight_steps(&block)
      steps = Homebrew::InstallSteps::DSL.build(&block)
      postflight = Cask::Artifact::PostflightSteps.new(cask, steps)
      cask.artifacts.add(postflight)
      postflight
    end

    def installer_mode(app_path)
      (app_path/"installer.sh").stat.mode & 0777
    end

    def install_with_script_steps(mode)
      postflight = add_postflight_steps do
        set_permissions ["Renamed App.app/installer.sh", "Renamed App.app/uninstaller.sh"], mode,
                        base: :appdir, recursive: false
        run "Renamed App.app/installer.sh", args: ["{{version}}"], base: :appdir, sudo: true
      end

      install_phase
      postflight
    end

    test_each([["0755", :stubbed], ["755", :stubbed], ["0755", :macos], ["0755", :linux]]) do |mode, platform|
      context "with mode #{mode} and the #{platform} sandbox",
              needs_linux: platform == :linux, needs_macos: platform == :macos,
              real_sandbox: platform != :stubbed do
        it "prepares permissions before installing the app" do
          install_with_script_steps(mode)
          expect([installer_mode(target_path), (target_path/"uninstaller.sh").stat.mode & 0777]).to eq([0755, 0755])
        end

        it "runs the installed script with elevated privileges" do
          postflight = install_with_script_steps(mode)
          expect(command).not_to receive(:run!).with("/usr/bin/sandbox-exec", any_args)
          expect(command).to receive(:run).with(target_path/"installer.sh", run_options).and_return(success)
          postflight.install_phase(command:)
        end
      end
    end

    test_each(%w[0755 755]) do |mode|
      it "prepares the staged paths with mode #{mode}" do
        install_with_script_steps(mode)
        expect(prepared_steps).to eq([{
          "type" => "set_permissions", "permissions" => mode, "non_recursive" => true,
          "paths" => %w[installer.sh uninstaller.sh].map do |name|
            { "base" => "staged_path", "path" => "caffeine_darwin/#{name}" }
          end
        }])
      end
    end

    test_each([false, true]) do |reverse_steps|
      context "with reverse_steps set to #{reverse_steps}" do
        subject(:second_app) { described_class.new(cask, "second_darwin", target: "Second App.app") }

        before do
          FileUtils.cp_r(source_path, second_app.source)
          cask.artifacts.add(second_app)
          add_postflight_steps do
            names = ["Renamed App.app", "Second App.app"]
            (reverse_steps ? names.reverse : names).each do |name|
              set_permissions "#{name}/installer.sh", "0755", base: :appdir, recursive: false
            end
          end

          install_phase
        end

        it "prepares both apps" do
          aggregate_failures do
            expect(installer_mode(second_app.source)).to eq(0644)
            second_app.install_phase(command:)

            expect([installer_mode(target_path), installer_mode(second_app.target)]).to eq([0755, 0755])
          end
        end
      end
    end

    test_each([
      ["group writes", "0770", :appdir, false, "Renamed App.app/installer.sh"],
      ["group writes with world reads", "0775", :appdir, false, "Renamed App.app/installer.sh"],
      ["world writes", "0777", :appdir, false, "Renamed App.app/installer.sh"],
      ["special bits", "4755", :appdir, false, "Renamed App.app/installer.sh"],
      ["symbolic modes", "+x", :appdir, false, "Renamed App.app/installer.sh"],
      ["invalid octal modes", "0755x", :appdir, false, "Renamed App.app/installer.sh"],
      ["recursive changes", "0755", :appdir, true, "Renamed App.app/installer.sh"],
      ["staged paths", "0755", :staged_path, false, "caffeine_darwin/installer.sh"],
      ["an undeclared app", "0755", :appdir, false, "Other.app/installer.sh"],
      ["globs", "0755", :appdir, false, "Renamed App.app/*.sh"],
      ["traversal", "0755", :appdir, false, "Renamed App.app/../Renamed App.app/installer.sh"],
      ["absolute paths", "0755", :appdir, false, "/Applications/Renamed App.app/installer.sh"],
      ["app roots", "0755", :appdir, false, "Renamed App.app"],
      ["mixed paths", "0755", :appdir, false, ["Renamed App.app/installer.sh", "Other.app/script"]],
    ]) do |description, mode, base, recursive, paths|
      context "with #{description}" do
        before do
          add_postflight_steps do
            set_permissions(paths, mode, base:, recursive:)
            set_permissions "Renamed App.app/installer.sh", "0755", base: :appdir, recursive: false
          end

          install_phase
        end

        it "does not prepare permissions" do
          expect(installer_mode(target_path)).to eq(0644)
        end
      end
    end

    test_each(%w[guarded preceding_command unavailable_sandbox adopt]) do |condition|
      context "with #{condition}" do
        before do
          allow(Sandbox).to receive(:available?).and_return(false) if condition == "unavailable_sandbox"
          add_postflight_steps do
            run "/usr/bin/true" if condition == "preceding_command"
            if condition == "guarded"
              if_path_exists "Renamed App.app/installer.sh", base: :appdir do
                set_permissions "Renamed App.app/installer.sh", "0755", base: :appdir, recursive: false
              end
            else
              set_permissions "Renamed App.app/installer.sh", "0755", base: :appdir, recursive: false
            end
          end

          app.install_phase(command:, adopt: condition == "adopt")
        end

        it "does not prepare permissions" do
          expect(installer_mode(target_path)).to eq(0644)
        end
      end
    end

    test_each_hash({
      symlink:           "installer.sh",
      hardlink:          "installer.sh",
      directory_symlink: "linked/installer.sh",
    }) do |link_type, relative_path|
      context "with a #{link_type} to a file outside the app" do
        before do
          write_test_file(outside, "#!/bin/sh\n").chmod 0644
          (source_path/"installer.sh").unlink
          if link_type == :directory_symlink
            File.symlink(outside.dirname, source_path/"linked")
          elsif link_type == :symlink
            File.symlink(outside, source_path/"installer.sh")
          else
            File.link(outside, source_path/"installer.sh")
          end
          add_postflight_steps do
            set_permissions "Renamed App.app/#{relative_path}", "0755", base: :appdir, recursive: false
          end

          install_phase
        end

        it "does not prepare permissions" do
          expect(outside.stat.mode & 0777).to eq(0644)
        end
      end
    end
  end

  def expect_separate_apps
    expect([source_path, target_path]).to all(be_a_directory)
    expect(File.identical?(source_path, target_path)).to be false
    expect(target_path/"Contents/Info.plist").not_to exist
  end

  def expect_installed_app
    expect(source_path).to be_a_symlink
    expect(target_path).to be_a_directory
    expect(target_path/"Contents/Info.plist").to exist
  end

  describe "install_phase when the target already exists" do
    before { target_path.mkpath }

    it "avoids clobbering an existing app", :aggregate_failures do
      expect { install_phase }.to raise_error(
        Cask::CaskError,
        "It seems there is already an App at '#{target_path}'.",
      )

      expect(source_path).to be_a_directory
      expect(target_path).to be_a_directory
      expect(File.identical?(source_path, target_path)).to be false

      contents_path = target_path.join("Contents/Info.plist")
      expect(contents_path).not_to exist
    end
  end

  describe "install_phase with an existing target and the adopt option" do
    before { target_path.mkpath }

    let(:install_options) { super().merge(adopt: true) }

    it "avoids clobbering the existing app if brew manages updates when the cask does not auto_updates",
       :aggregate_failures do
      stdout = <<~EOS
        ==> Adopting existing App at '#{target_path}'
      EOS

      expect { install_phase }
        .to output(stdout).to_stdout
        .and raise_error(Cask::CaskError, "It seems the existing App is different from the one being installed.")
      expect_separate_apps
    end

    describe "when the cask auto_updates" do
      before do
        target_path.delete
        FileUtils.cp_r source_path, target_path
        File.write(target_path.join("Contents/Info.plist"), "different")
      end

      let(:install_options) { super().merge(auto_updates: true) }

      it "adopts the existing app", :aggregate_failures do
        stdout = <<~EOS
          ==> Adopting existing App at '#{target_path}'
        EOS

        stderr = ""

        expect { install_phase }
          .to output(stdout).to_stdout
          .and output(stderr).to_stderr

        expect(source_path).to be_a_symlink
        expect(target_path).to be_a_directory

        contents_path = target_path.join("Contents/Info.plist")
        expect(contents_path).to exist
        expect(File.read(contents_path)).to eq("different")
      end
    end

    context "when the target compares the same as the source" do
      let(:stdout) do
        <<~EOS
          ==> Adopting existing App at '#{target_path}'
        EOS
      end

      before do
        target_path.delete
        FileUtils.cp_r source_path, target_path

        stdout
      end

      it "adopts the existing app", :aggregate_failures do
        expect { install_phase }.to output(stdout).to_stdout.and output("").to_stderr

        expect(source_path).to be_a_symlink
        expect(target_path).to be_a_directory

        contents_path = target_path.join("Contents/Info.plist")
        expect(contents_path).to exist
      end
    end

    context "when both apps have bundle versions" do
      def stub_bundle_versions(source_version, target_version)
        { source_path => source_version, target_path => target_version }.each do |app_path, version|
          info_plist = app_path/"Contents/Info.plist"
          info_plist.dirname.mkpath
          info_plist.write("plist")
          bundle_version = Homebrew::BundleVersion.new("1.2.3", version)
          allow(Homebrew::BundleVersion).to receive(:from_info_plist).with(info_plist).and_return(bundle_version)
        end
      end

      it "adopts an existing app with the same versions without comparing its contents", :aggregate_failures do
        stub_bundle_versions("123", "123")
        expect(command).not_to receive(:run).with("/usr/bin/diff", any_args)

        install_phase

        expect(source_path).to be_a_symlink
        expect(target_path.children.map { |child| child.basename.to_s }).to eq(["Contents"])
      end

      it "refuses to adopt an existing app with a different version" do
        stub_bundle_versions("123", "122")

        expect { install_phase }
          .to output(/The bundle version of #{source_path} is 123 but is 122 for #{target_path}!/).to_stderr
          .and raise_error(Cask::CaskError, "It seems the existing App is different from the one being installed.")
      end
    end
  end

  describe "install_phase when a predecessor left an empty directory and the staged artifact is a file" do
    before do
      target_path.mkpath
      FileUtils.rm_r source_path
      FileUtils.touch source_path
    end

    it "replaces the directory with the file", :aggregate_failures do
      expect(Cask::Utils).not_to receive(:gain_permissions_remove)

      app.install_phase(command:, predecessor: cask)

      expect(target_path).to be_a_file
      expect(source_path).to be_a_symlink
    end

    it "removes the directory with elevated permissions if needed when forced", :aggregate_failures do
      expect(Cask::Utils).to receive(:gain_permissions_remove).with(target_path, command:).and_call_original

      app.install_phase(command:, predecessor: cask, force: true)

      expect(target_path).to be_a_file
    end
  end

  describe "install_phase when the target directory is not writable" do
    before do
      appdir = target_path.dirname
      allow(app.target).to receive(:dirname).and_return(appdir)
      allow(appdir).to receive(:writable?).and_return(false)
      allow(command).to receive(:run!).and_call_original
    end

    it "copies the app with elevated permissions if needed and removes the staged copy", :aggregate_failures do
      expect(command).to receive(:run!).with("/bin/cp", args: ["-pR", source_path, target_path], sudo: nil)
                                       .and_call_original

      install_phase

      expect(target_path/"Contents/MacOS/Caffeine").to exist
      expect(source_path).to be_a_symlink
    end
  end

  describe "install_phase with an existing target and the force option" do
    before do
      target_path.mkpath
      allow(User).to receive(:current).and_return(User.new("fake_user"))
    end

    let(:install_options) { super().merge(force: true) }

    it "target is both writable and user-owned overwrites the existing app", :aggregate_failures do
      stdout = <<~EOS
        ==> Removing App '#{target_path}'
        ==> Moving App 'Caffeine.app' to '#{target_path}'
      EOS

      stderr = <<~EOS
        Warning: It seems there is already an App at '#{target_path}'; overwriting.
      EOS

      expect { install_phase }
        .to output(stdout).to_stdout
        .and output(stderr).to_stderr

      expect(source_path).to be_a_symlink
      expect(target_path).to be_a_directory

      contents_path = target_path.join("Contents/Info.plist")
      expect(contents_path).to exist
    end

    describe "target is user-owned but contains read-only files" do
      before do
        FileUtils.touch "#{target_path}/foo"
        FileUtils.chmod 0555, target_path
      end

      after do
        FileUtils.chmod 0755, target_path
      end

      it "overwrites the existing app", :aggregate_failures do
        expect(command).to receive(:run).and_call_original.at_least(:once)

        stdout = <<~EOS
          ==> Removing App '#{target_path}'
          ==> Moving App 'Caffeine.app' to '#{target_path}'
        EOS

        stderr = <<~EOS
          Warning: It seems there is already an App at '#{target_path}'; overwriting.
        EOS

        expect { install_phase }
          .to output(stdout).to_stdout
          .and output(stderr).to_stderr

        expect(source_path).to be_a_symlink
        expect(target_path).to be_a_directory

        contents_path = target_path.join("Contents/Info.plist")
        expect(contents_path).to exist
      end
    end
  end

  describe "uninstall_phase" do
    def uninstall_phase = app.uninstall_phase(command:, force: install_options.fetch(:force))

    after do
      FileUtils.chmod 0755, target_path if target_path.exist?
      FileUtils.chmod 0755, source_path if source_path.exist?
    end

    it "deletes managed apps", :aggregate_failures do
      install_phase

      expect(target_path).to exist

      uninstall_phase

      expect(target_path).not_to exist
    end

    it "backs up read-only managed apps" do
      install_phase

      FileUtils.chmod 0544, target_path

      uninstall_phase

      expect(source_path).to be_a_directory
    end

    it "backs up read-only apps without sudo when renaming needs write access", :aggregate_failures do
      install_phase
      FileUtils.chmod 0544, target_path
      # Changing parents needs write access everywhere, like any directory rename before macOS 26.4.
      allow_any_instance_of(Pathname).to receive(:rename).and_wrap_original do |rename, destination|
        moved = mktmpdir/"backup"
        File.rename(rename.receiver, moved)
        File.rename(moved, destination)
      end
      expect(command).not_to receive(:run).with(anything, hash_including(sudo: true))

      uninstall_phase

      expect(source_path.stat.mode & 0777).to eq(0544)
    end

    it "backs up apps when only sudo can rename them" do
      install_phase
      allow_any_instance_of(Pathname).to receive(:rename).and_raise(Errno::EACCES)

      uninstall_phase

      expect(source_path/"Contents/Info.plist").to exist
    end

    it "uses clonefile copy arguments on supported macOS versions", :needs_macos do
      install_phase

      allow(MacOS).to receive(:version).and_return(MacOSVersion.from_symbol(:sonoma))

      expect(app.backup_copy_args(target_path, source_path)).to eq(["-c", "-pR", "#{target_path}/.", source_path])
    end

    it "uses portable copy arguments on older macOS versions", :needs_macos do
      install_phase

      allow(MacOS).to receive(:version).and_return(MacOSVersion.from_symbol(:ventura))

      expect(app.backup_copy_args(target_path, source_path)).to eq(["-pR", "#{target_path}/.", source_path])
    end

    it "uses portable copy arguments across filesystems", :needs_macos do
      install_phase

      source_path = app.source
      target_path = app.target
      source_dir = source_path.dirname
      allow(MacOS).to receive(:version).and_return(MacOSVersion.from_symbol(:sonoma))
      allow(target_path).to receive(:stat).and_return(instance_double(File::Stat, dev: 1))
      allow(source_path).to receive(:dirname).and_return(source_dir)
      allow(source_dir).to receive(:stat).and_return(instance_double(File::Stat, dev: 2))

      expect(app.backup_copy_args(target_path, source_path)).to eq(["-pR", "#{target_path}/.", source_path])
    end

    it "shares data with the original on filesystems that support it on Linux", :needs_linux do
      install_phase

      expect(app.backup_copy_args(target_path, source_path))
        .to eq(["--reflink=auto", "-pR", "#{target_path}/.", source_path])
    end

    context "when something else replaced the Caskroom link" do
      before do
        install_phase
        source_path.unlink
        (source_path/"Stale").mkpath
      end

      it "refuses to overwrite it" do
        expect { uninstall_phase }
          .to raise_error(Cask::CaskError, "It seems there is already an App at '#{source_path}'.")
      end

      it "overwrites it with the installed app when forced", :aggregate_failures do
        expect { app.uninstall_phase(command:, force: true) }
          .to output(/It seems there is already an App at '#{source_path}'; overwriting\./).to_stderr

        expect(source_path.children.map { |child| child.basename.to_s }).to eq(["Contents"])
        expect(target_path).not_to exist
      end
    end

    it "removes the Caskroom link and fails when the installed app is missing", :aggregate_failures do
      install_phase
      FileUtils.rm_r target_path

      expect { uninstall_phase }
        .to raise_error(Cask::CaskError, "It seems the App source '#{target_path}' is not there.")
      expect(source_path).not_to be_a_symlink
    end

    it "keeps an app installed at a protected path", :aggregate_failures, :needs_macos do
      install_phase
      allow(MacOS).to receive(:undeletable?).with(target_path).and_return(true)

      expect { uninstall_phase }.to raise_error(
        Cask::CaskError,
        "Cannot remove #{target_path}: it is a standard macOS path or its parent directory is not writable.",
      )
      expect(source_path.readlink).to eq(target_path)
      expect(target_path/"Contents/MacOS/Caffeine").to exist
    end
  end

  describe ".english_description" do
    let(:setup_cask) { nil }

    it "labels the artifact as an app" do
      expect(described_class.english_description).to eq("Apps")
    end
  end

  describe "#summarize_installed" do
    context "without installation" do
      let(:setup_cask) { nil }

      it "includes the expected path in the missing app warning" do
        expect(app.summarize_installed).to match(/.*Missing App.*: #{target_path}/)
      end
    end

    it "returns the path to the installed app" do
      install_phase

      expect(app.summarize_installed).to eq("#{target_path} (#{target_path.abv})")
    end
  end

  describe "upgrade" do
    def contents_path = target_path/"Contents/Info.plist"

    def source_contents_path = source_path.join("Contents")

    let(:target_contents_path) { target_path.join("Contents") }

    def uninstall_for_upgrade
      app.uninstall_phase(command:, force: install_options.fetch(:force), successor: cask)
    end

    def install_upgrade
      app.install_phase(command:, **install_options.slice(:adopt, :force), predecessor: cask)
    end

    before do
      install_phase
    end

    context "when removal fails partway through" do
      def plist = target_path/"Contents/Info.plist"

      let!(:original) { plist.read }

      before do
        allow(Cask::Utils).to receive(:gain_permissions_remove).and_call_original
        allow(Cask::Utils).to receive(:gain_permissions_remove).with(plist.dirname, command:) do
          plist.unlink
          raise Errno::EACCES
        end
      end

      it "restores the installed app and link for a retry", :aggregate_failures do
        expect { app.uninstall_phase(command:, successor: cask) }.to raise_error(Errno::EACCES)
        expect([source_path.readlink, plist.read]).to eq([target_path, original])
        expect(source_path.dirname.children).to contain_exactly(source_path)
        allow(Cask::Utils).to receive(:gain_permissions_remove).with(plist.dirname, command:).and_call_original
        app.uninstall_phase(command:, successor: cask)
        expect((source_path/"Contents/Info.plist").read).to eq(original)
      end

      it "warns when it cannot restore the installed app" do
        allow(command).to receive(:run).with("/bin/cp", hash_including(args: array_including("-n")))
                                       .and_raise(Errno::ENOSPC)

        expect { app.uninstall_phase(command:, successor: cask) }
          .to raise_error(Errno::EACCES)
          .and output(/Could not roll back the backup at .*: No space left on device/).to_stderr
      end

      test_each_hash({
        "reports an error"             => "echo error >&2; exit 1",
        "exits silently with status 2" => "exit 2",
        "is killed"                    => "kill -KILL $$",
      }) do |failure, script|
        it "warns and keeps the backup when cp -n #{failure}" do
          allow(command).to receive(:run).with("/bin/cp", hash_including(args: array_including("-n"))) do
            SystemCommand.run("/bin/sh", args: ["-c", script], print_stderr: false)
          end

          aggregate_failures do
            expect { app.uninstall_phase(command:, successor: cask) }
              .to raise_error(Errno::EACCES).and output(/Could not roll back the backup at/).to_stderr
            expect(source_path.dirname.glob(".homebrew-backup-*/Contents/Info.plist").map(&:read)).to eq([original])
          end
        end
      end
    end

    context "when the backup copy fails" do
      before do
        allow(command).to receive(:run!).and_call_original
        allow(command).to receive(:run!).with("/bin/cp", any_args) do |_, args:, **|
          FileUtils.cp_r(target_path, args.last)
          raise Errno::ENOSPC
        end
      end

      it "keeps the installed app and its Caskroom link", :aggregate_failures do
        expect { app.uninstall_phase(command:, successor: cask) }.to raise_error(Errno::ENOSPC)
        expect(source_path.readlink).to eq(target_path)
        expect(source_path.dirname.children).to contain_exactly(source_path)
      end
    end

    context "without sudo" do
      before do
        allow(Dir).to receive(:home).and_return(target_path.parent.to_s)
        allow(command).to receive(:run).with("chgrp", hash_including(sudo: false))
                                       .and_return(instance_double(SystemCommand::Result, success?: false))
      end

      it "upgrades apps in the home directory" do
        expect(command).not_to receive(:run).with(anything, hash_including(sudo: true))

        app.uninstall_phase(command:, successor: cask)
        app.install_phase(command:, predecessor: cask)
      end
    end

    # Fix for https://github.com/Homebrew/homebrew-cask/issues/102721
    it "empties the installed directory without removing it", :aggregate_failures do
      expect([target_path, contents_path]).to all(exist)
      uninstall_for_upgrade
      expect(target_path).to exist
      expect(target_path.children).to be_empty
      expect(contents_path).not_to exist
    end

    it "reuses the same directory", :aggregate_failures do
      inode = target_path.stat.ino
      uninstall_for_upgrade
      install_upgrade
      expect([target_path, contents_path]).to all(exist)
      expect(target_path.stat.ino).to eq(inode)
    end

    describe "when quarantine support is unavailable" do
      it "reinstalls into the reused directory without copying xattrs", :aggregate_failures, :needs_macos do
        allow(Cask::Quarantine).to receive(:available?).and_return(false)
        expect(MacOS::FFI).not_to receive(:copy_xattrs)

        app.uninstall_phase(command:, force: install_options.fetch(:force), successor: cask)
        app.install_phase(command:, **install_options.slice(:adopt, :force), predecessor: cask)

        expect(target_path.join("Contents/Info.plist")).to exist
      end
    end

    test_each([
      ["Operation not permitted", Cask::CaskError, /App Management permissions/],
      ["Permission denied", Cask::CaskError, /App Management permissions/],
      ["Input/output error", ErrorDuringExecution, %r{Input/output error}],
    ]) do |reason, error_class, message|
      context "when the system blocks app changes and elevated rm reports #{reason}" do
        before do
          allow(OnSystem).to receive(:os_condition_met?).with(:ventura, :or_newer).and_return(true)
          allow(Cask::Quarantine).to receive(:app_management_permissions_granted?).and_return(false)
          allow(app).to receive(:undeletable?).and_return(false)
          allow(app.target).to receive(:parent).and_return(instance_double(Pathname, writable?: false))
          allow(command).to receive(:run!).and_call_original
          rm_args = ["-R", "-f", "--", target_path]
          allow(command).to receive(:run!).with("/bin/rm", args: rm_args, sudo: nil, print_stderr: false)
                                          .and_raise(ErrorDuringExecution.new(
                                                       ["/usr/bin/sudo", "--", "/bin/rm", *rm_args],
                                                       status: 1,
                                                       output: [[:stderr, "rm: #{target_path}: #{reason}\n"]],
                                                     ))
        end

        it "reports #{error_class}" do
          expect { app.uninstall_phase(command:, successor: cask) }.to raise_error(error_class, message)
        end
      end
    end

    describe "when the system blocks modifying apps when removing the whole app is also denied" do
      before do
        allow(OnSystem).to receive(:os_condition_met?).with(:ventura, :or_newer).and_return(true)
        allow(Cask::Quarantine).to receive(:app_management_permissions_granted?).and_return(false)
        allow(Cask::Utils).to receive(:gain_permissions_remove).and_call_original
      end

      it "explains how to grant access" do
        allow(Cask::Utils).to receive(:gain_permissions_remove).with(target_path, command:).and_raise(Errno::EPERM)

        expect { app.uninstall_phase(command:, successor: cask) }
          .to raise_error(Cask::CaskError, /System Settings → Privacy & Security → App Management/)
      end
    end

    describe "when the system blocks modifying apps with a failed write probe" do
      let(:file_write) do
        receive(:write).with(target_path / ".homebrew-write-test",
                             instance_of(String)).and_raise(Errno::EACCES)
      end

      let!(:target_contents_path) { target_path.join("Contents") }

      it "uninstalls and reinstalls the app", :aggregate_failures do
        expect(File).to file_write

        app.uninstall_phase(command:, force: install_options.fetch(:force), successor: cask)
        expect(target_path).not_to exist

        app.install_phase(command:, **install_options.slice(:adopt, :force), predecessor: cask)
        expect(target_contents_path).to exist
      end
    end

    def stub_root_owned_directory
      allow(app.target).to receive_messages(writable?: false, owned?: false)
      allow(command).to receive(:run!).with(any_args).and_call_original
    end

    describe "when the directory is owned by root" do
      before { stub_root_owned_directory }

      it "copies the contents without moving them", :aggregate_failures do
        expect(command).to receive(:run!).with("/bin/cp", args: ["-pR", source_contents_path, target_path], sudo: nil)
                                         .and_call_original
        expect(FileUtils).not_to receive(:move).with(source_contents_path, an_instance_of(Pathname))
        uninstall_for_upgrade
        install_upgrade
      end

      it "reuses the same directory", :aggregate_failures do
        uninstall_for_upgrade
        expect(target_contents_path).not_to exist
        expect([target_path, source_contents_path]).to all(exist)
        install_upgrade
        expect(target_contents_path).to exist
      end
    end

    describe "when the directory is owned by root when the system blocks modifying apps" do
      before do
        stub_root_owned_directory

        target_contents_path

        allow(command).to receive(:run!).with(any_args).and_call_original
      end

      let(:run_command) do
        receive(:run!)
          .with("touch", args: [target_path / ".homebrew-write-test"], print_stderr: false, sudo: nil)
          .and_raise(ErrorDuringExecution.new([], status: 1,
        output: [[:stderr, "touch: #{target_path}/.homebrew-write-test: Operation not permitted\n"]], secrets: []))
      end

      def target_contents_path = target_path.join("Contents")

      it "uninstalls and reinstalls the app", :aggregate_failures do
        expect(command).to run_command

        app.uninstall_phase(command:, force: install_options.fetch(:force), successor: cask)
        expect(target_path).not_to exist

        app.install_phase(command:, **install_options.slice(:adopt, :force), predecessor: cask)
        expect(target_contents_path).to exist
      end
    end
  end
end
