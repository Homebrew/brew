# typed: true
# frozen_string_literal: true

require_relative "shared_examples/uninstall_zap"
require "securerandom"

RSpec.describe Cask::Artifact::Uninstall, :cask do
  before { allow(Cask::Artifact::AbstractUninstall).to receive(:ancestor_bundle_ids).and_return([]) }

  describe "#uninstall_phase" do
    let(:fake_system_command) { NeverSudoSystemCommand }

    include_examples "uninstall/zap directive dispatch"

    context "when sudo is disabled" do
      let(:cask) { Cask::CaskLoader.from_path(cask_path("with-uninstall-launchctl")) }

      it "removes user services without probing system services" do
        ENV["HOMEBREW_NO_SUDO"] = "1"
        allow(Homebrew::Services::System).to receive(:launchctl_find_service)
          .with("my.fancy.package.service", sudo: false)
          .and_return(["", true, :launchctl_print])
        allow(fake_system_command).to receive(:run)
          .with("/bin/launchctl", args: ["remove", "my.fancy.package.service"],
                must_succeed: false, sudo: false, sudo_as_root: false)
          .and_return(instance_double(SystemCommand::Result, success?: true))
        allow(artifact).to receive(:sleep)

        expect { artifact.uninstall_phase(command: fake_system_command) }.not_to raise_error
      end
    end

    shared_context "when checking for system launchctl services" do
      let(:cask) { Cask::CaskLoader.from_path(cask_path("with-uninstall-launchctl")) }

      let(:fake_system_command) { class_double(SystemCommand) }

      let(:service) { "my.fancy.package.service" }

      let(:system_plists) do
        [Pathname.new(TEST_TMPDIR)/"LaunchAgents/#{service}.plist",
         Pathname.new(TEST_TMPDIR)/"LaunchDaemons/#{service}.plist"]
      end

      before do
        allow(Homebrew::Services::System).to receive(:launchctl_find_service)
          .with(service, sudo: false)
          .and_return(["", false, :launchctl_list])
        allow(Pathname).to receive(:new).and_call_original
        allow(Pathname).to receive(:new).with("/Library/LaunchAgents/#{service}.plist").and_return(system_plists[0])
        allow(Pathname).to receive(:new).with("/Library/LaunchDaemons/#{service}.plist").and_return(system_plists[1])
        system_plists.each { |path| path.dirname.mkpath }
      end

      after do
        system_plists.each do |path|
          path.unlink if path.exist?
          path.dirname.rmdir
        end
      end
    end

    context "when checking for system launchctl services" do
      include_context "when checking for system launchctl services"

      it "avoids sudo if the system service and plists are absent" do
        allow(fake_system_command).to receive(:run)
          .with("/bin/launchctl", args: ["print", "system/#{service}"], must_succeed: false, print_stderr: false)
          .and_return(instance_double(SystemCommand::Result, exit_status: 113))
        expect(SystemCommand).not_to receive(:sudo_available?)

        artifact.uninstall_phase(command: fake_system_command)
      end

      it "retains privileged cleanup when a system service is present" do
        allow(fake_system_command).to receive(:run)
          .with("/bin/launchctl", args: ["print", "system/#{service}"], must_succeed: false, print_stderr: false)
          .and_return(instance_double(SystemCommand::Result, exit_status: 0))
        expect(SystemCommand).to receive(:sudo_available?).and_return(false)

        artifact.uninstall_phase(command: fake_system_command)
      end

      it "retains privileged cleanup when the system lookup is inconclusive" do
        allow(fake_system_command).to receive(:run)
          .with("/bin/launchctl", args: ["print", "system/#{service}"], must_succeed: false, print_stderr: false)
          .and_return(instance_double(SystemCommand::Result, exit_status: 1))
        expect(SystemCommand).to receive(:sudo_available?).and_return(false)

        artifact.uninstall_phase(command: fake_system_command)
      end

      it "retains privileged cleanup when a system plist exists" do
        system_plists.first.write("")
        expect(SystemCommand).to receive(:sudo_available?).and_return(false)

        artifact.uninstall_phase(command: fake_system_command)
      end

      it "retains privileged cleanup when a system plist directory cannot be inspected" do
        directory = system_plists.first.dirname
        allow(system_plists.first).to receive(:dirname).and_return(directory)
        allow(directory).to receive(:readable?).and_return(false)
        expect(SystemCommand).to receive(:sudo_available?).and_return(false)

        artifact.uninstall_phase(command: fake_system_command)
      end
    end

    context "when checking for system launchctl services and the system service is absent" do
      include_context "when checking for system launchctl services"

      before do
        allow(Homebrew::Services::System).to receive(:launchctl_find_service).with(service, sudo: false)
                                                                             .and_return(["", true, :launchctl_print])
        allow(fake_system_command).to receive(:run)
          .with("/bin/launchctl", args: ["print", "system/#{service}"], must_succeed: false, print_stderr: false)
          .and_return(instance_double(SystemCommand::Result, exit_status: 113))
        allow(artifact).to receive(:sleep)
      end

      it "removes a user service without requesting sudo" do
        expect(fake_system_command).to receive(:run)
          .with("/bin/launchctl", args: ["remove", service], must_succeed: false, sudo: false, sudo_as_root: false)
          .and_return(instance_double(SystemCommand::Result, success?: true))

        artifact.uninstall_phase(command: fake_system_command)
      end
    end

    context "with a real user launchctl job", :needs_macos do
      let(:service) { "org.homebrew.test.launchctl-#{SecureRandom.hex(12)}" }

      let(:artifact) do
        described_class.new(Cask::CaskLoader.from_path(cask_path("with-uninstall-launchctl")), launchctl: service)
      end

      let(:system_job) do
        SystemCommand.run("/bin/launchctl", args: ["print", "system/#{service}"], must_succeed: false,
                                                 print_stderr: false)
      end

      let(:owns_launchd_session) do
        Integer(SystemCommand.run!("/bin/launchctl", args: ["manageruid"]).stdout) == Process.uid
      end

      after do
        if owns_launchd_session
          SystemCommand.run("/bin/launchctl", args: ["remove", service], must_succeed: false, print_stderr: false)
        end
      end

      def list_service
        SystemCommand.run("/bin/launchctl", args: ["list", service], print_stderr: false)
      end

      before do
        skip "The launchd session belongs to another user." unless owns_launchd_session

        ENV.delete("HOMEBREW_NO_SUDO")
        SystemCommand.run!("/bin/launchctl", args: ["submit", "-l", service, "--", "/usr/bin/true"])
      end

      it "removes the job without sudo", :aggregate_failures, :integration_test do
        expect(list_service).to be_success
        expect(system_job.exit_status).to eq(113)
        expect(SystemCommand).not_to receive(:sudo_available?)
        artifact.uninstall_phase(command: SystemCommand)
        Timeout.timeout(10) { sleep 0.1 while list_service.success? }
      end
    end

    it "does not query sudo for unmatched service wildcards" do
      artifact = described_class.new(Cask::CaskLoader.from_path(cask_path("with-uninstall-launchctl")),
                                     launchctl: "unmatched.*")
      allow(artifact).to receive(:find_launchctl_with_wildcard).and_return([])

      expect(SystemCommand).not_to receive(:sudo_available?)

      artifact.uninstall_phase(command: fake_system_command)
    end

    context "with launchctl plists on disk" do
      let(:cask) { Cask::CaskLoader.from_path(cask_path("with-uninstall-launchctl")) }
      let(:fake_system_command) { class_double(SystemCommand) }
      let(:removal_options) { { must_succeed: false, sudo: false, sudo_as_root: false } }

      before do
        ENV["HOME"] = mktmpdir.to_s
        ENV["HOMEBREW_NO_SUDO"] = "1"
        allow(Homebrew::Services::System).to receive(:launchctl_find_service).and_return(["", false, :launchctl_list])
      end

      it "deletes the plist of a user service" do
        plist = Pathname("#{Dir.home}/Library/LaunchAgents/my.fancy.package.service.plist")
        plist.dirname.mkpath
        FileUtils.touch plist

        expect(fake_system_command).to receive(:run).with("/bin/rm", args: ["-f", "--", plist], **removal_options)

        artifact.uninstall_phase(command: fake_system_command)
      end

      it "unloads and deletes a service given as a plist path", :aggregate_failures do
        plist = (mktmpdir/"my.fancy.package.service.plist").tap { |path| FileUtils.touch path }.to_s
        artifact = described_class.new(cask, launchctl: plist)
        allow(artifact).to receive(:sleep)

        expect(fake_system_command).to receive(:run)
          .with("/bin/launchctl", args: ["unload", "-w", "--", plist], **removal_options)
          .ordered
        expect(fake_system_command).to receive(:run)
          .with("/bin/rm", args: ["-f", "--", plist], **removal_options)
          .ordered

        artifact.uninstall_phase(command: fake_system_command)
      end
    end

    context "when removing login items" do
      subject(:artifact) { described_class.new(cask, login_item: "Fancy") }

      let(:cask) { Cask::CaskLoader.from_path(cask_path("with-uninstall-launchctl")) }

      def login_item_removal(type, id)
        script = %Q(tell application "System Events" to delete every login item whose #{type} is "#{id}")
        ["osascript", hash_including(args: ["-e", script])]
      end

      before { allow(artifact).to receive(:sleep) }

      it "removes the login items of the cask's apps by path before the named ones", :aggregate_failures do
        removed = instance_double(SystemCommand::Result, success?: true)

        expect(SystemCommand).to receive(:run)
          .with(*login_item_removal("path", Pathname(cask.config.appdir)/"Fancy.app"))
          .ordered
          .and_return(removed)
        expect(SystemCommand).to receive(:run)
          .with(*login_item_removal("name", "Fancy"))
          .ordered
          .and_return(removed)

        artifact.uninstall_phase(command: fake_system_command)
      end

      it "explains how to grant Automation access when removal fails" do
        allow(SystemCommand).to receive(:run)
          .with("osascript", anything)
          .and_return(instance_double(SystemCommand::Result, success?: false))

        expect { artifact.uninstall_phase(command: fake_system_command) }
          .to output(/Removal of login item Fancy failed\. Enable Automation access/).to_stderr
      end
    end

    it "rejects a script directive without an executable" do
      artifact = described_class.new(Cask::CaskLoader.from_path(cask_path("with-uninstall-script")),
                                     script: { args: ["--please"] })

      expect { artifact.uninstall_phase(command: fake_system_command) }
        .to raise_error(Cask::CaskInvalidError, /uninstall :script without :executable\./)
    end

    def dispatch_directive(directive)
      have_received(:dispatch_uninstall_directive).with(directive, hash_including(command: fake_system_command))
    end

    shared_context "with recorded uninstall directives" do |fixture|
      let(:cask) { Cask::CaskLoader.from_path(cask_path(fixture)) }
      let(:artifact) { cask.artifacts.find { |entry| entry.is_a?(described_class) } }

      before { allow(artifact).to receive(:dispatch_uninstall_directive) }
    end

    context "when the cask declares a quit directive" do
      include_context "with recorded uninstall directives", "with-uninstall-quit"

      it "invokes :quit during upgrade" do
        artifact.uninstall_phase(upgrade: true, command: fake_system_command)

        expect(artifact).to dispatch_directive(:quit)
      end

      it "skips :quit during upgrade when quit is false" do
        artifact.uninstall_phase(upgrade: true, quit: false, command: fake_system_command)

        expect(artifact).not_to dispatch_directive(:quit)
      end

      it "invokes :quit during reinstall" do
        artifact.uninstall_phase(reinstall: true, command: fake_system_command)

        expect(artifact).to dispatch_directive(:quit)
      end
    end

    context "when the cask declares a signal directive" do
      include_context "with recorded uninstall directives", "with-uninstall-signal"

      it "skips :signal by default during upgrade" do
        artifact.uninstall_phase(upgrade: true, command: fake_system_command)

        expect(artifact).not_to dispatch_directive(:signal)
      end

      it "skips :signal by default during reinstall" do
        artifact.uninstall_phase(reinstall: true, command: fake_system_command)

        expect(artifact).not_to dispatch_directive(:signal)
      end
    end

    context "when the cask opts into signalling on upgrade" do
      include_context "with recorded uninstall directives", "with-uninstall-signal-on-upgrade"

      it "invokes :signal during upgrade" do
        artifact.uninstall_phase(upgrade: true, command: fake_system_command)

        expect(artifact).to dispatch_directive(:signal)
      end

      it "invokes :signal during reinstall" do
        artifact.uninstall_phase(reinstall: true, command: fake_system_command)

        expect(artifact).to dispatch_directive(:signal)
      end
    end

    context "when the cask opts into both directives on upgrade" do
      include_context "with recorded uninstall directives", "with-uninstall-both-on-upgrade"

      it "invokes both quit and signal during upgrade when on_upgrade: :signal", :aggregate_failures do
        artifact.uninstall_phase(upgrade: true, command: fake_system_command)
        expect(artifact).to dispatch_directive(:quit)
        expect(artifact).to dispatch_directive(:signal)
      end
    end

    context "when the cask opts into quitting alone on upgrade" do
      include_context "with recorded uninstall directives", "with-uninstall-quit-only-on-upgrade"

      it "invokes quit but not signal during upgrade without on_upgrade: :signal", :aggregate_failures do
        artifact.uninstall_phase(upgrade: true, command: fake_system_command)
        expect(artifact).to dispatch_directive(:quit)
        expect(artifact).not_to dispatch_directive(:signal)
      end
    end
  end

  describe "#uninstall_quit" do
    let(:cask) { Cask::CaskLoader.from_path(cask_path("with-uninstall-quit")) }
    let(:artifact) { cask.artifacts.find { |a| a.is_a?(described_class) } }

    let(:fake_system_command) { NeverSudoSystemCommand }

    before do
      allow(User.current).to receive(:gui?).and_return true
      allow(artifact).to receive(:quit).and_return(instance_double(SystemCommand::Result, success?: true))
    end

    it "does not quit the application hosting the `brew` process", :aggregate_failures do
      allow(artifact).to receive(:running?).with("com.example.app").and_return(true)
      allow(Cask::Artifact::AbstractUninstall).to receive(:ancestor_bundle_ids).and_return(["com.Example.App"])

      expect(artifact).not_to receive(:quit)
      expect do
        artifact.uninstall_quit("com.example.app", upgrade: true, command: fake_system_command)
      end.to output(/Skipping quitting application 'com.example.app'/).to_stderr

      expect(artifact.bundle_ids_to_reopen).to be_empty
    end

    it "quits every running application matching a wildcard" do
      allow(artifact).to receive(:running_bundle_ids)
        .and_return(["com.example.app", "com.example.app.helper", "com.other.app"])
      allow(artifact).to receive(:running?).with("com.example.app").and_return(true, false)
      allow(artifact).to receive(:running?).with("com.example.app.helper").and_return(true, false)

      artifact.uninstall_quit("com.example.app*", upgrade: true, command: fake_system_command)

      expect(artifact.bundle_ids_to_reopen).to eq ["com.example.app", "com.example.app.helper"]
    end

    it "matches a wildcard without regard to case" do
      allow(artifact).to receive(:running_bundle_ids).and_return(["com.example.app"])
      allow(artifact).to receive(:running?).with("com.example.app").and_return(true, false)

      artifact.uninstall_quit("com.Example.App*", upgrade: true, command: fake_system_command)

      expect(artifact.bundle_ids_to_reopen).to eq ["com.example.app"]
    end

    it "anchors a wildcard to the whole bundle ID" do
      allow(artifact).to receive(:running_bundle_ids).and_return(["org.other.com.example.app"])

      expect(artifact).not_to receive(:running?)

      artifact.uninstall_quit("com.example*", upgrade: true, command: fake_system_command)
    end

    it "does not list running applications without a GUI", :aggregate_failures do
      allow(User.current).to receive(:gui?).and_return(false)

      expect(artifact).not_to receive(:running_bundle_ids)

      expect { artifact.uninstall_quit("com.example.app*", upgrade: true, command: fake_system_command) }
        .to output(/Not logged into a GUI/).to_stderr
    end

    it "does not list running applications without a wildcard" do
      allow(artifact).to receive(:running?).and_return(false)

      expect(artifact).not_to receive(:running_bundle_ids)

      artifact.uninstall_quit("com.example.app", upgrade: true, command: fake_system_command)
    end
  end

  describe "quitting applications with osascript" do
    subject(:artifact) { cask.artifacts.find { |a| a.is_a?(described_class) } }

    let(:cask) { Cask::CaskLoader.from_path(cask_path("with-uninstall-quit")) }
    let(:bundle_id) { "my.fancy.package.app" }

    def osascript(script_fragment, *bundle_ids, **options)
      script = a_string_including(script_fragment)
      ["osascript", hash_including(args: ["-l", "JavaScript", "-e", script, *bundle_ids], **options)]
    end

    def running_result(running)
      instance_double(SystemCommand::Result, status: instance_double(Process::Status, success?: running))
    end

    before { allow(User.current).to receive(:gui?).and_return(true) }

    it "quits a running application and waits until it has stopped", :aggregate_failures do
      allow(SystemCommand).to receive(:run)
        .with(*osascript("app.running()", bundle_id, print_stderr: true))
        .and_return(running_result(true), running_result(false))
      expect(SystemCommand).to receive(:run)
        .with(*osascript("app.quit()", bundle_id, print_stderr: false))
        .once
        .and_return(instance_double(SystemCommand::Result))

      expect { artifact.uninstall_quit(bundle_id) }
        .to output(/Application 'my.fancy.package.app' quit successfully\./).to_stdout
    end

    it "does not ask an application that is not running to quit" do
      allow(SystemCommand).to receive(:run)
        .with(*osascript("app.running()", bundle_id, print_stderr: true))
        .and_return(running_result(false))

      expect { artifact.uninstall_quit(bundle_id) }.not_to output(/Quitting application/).to_stdout
    end

    it "expands a wildcard to the running applications that osascript lists", :aggregate_failures do
      running_bundle_ids = "com.example.app\n com.example.app.helper \n\ncom.other.app\n"
      allow(SystemCommand).to receive(:run)
        .with(*osascript("runningApplications"))
        .and_return(instance_double(SystemCommand::Result, stdout: running_bundle_ids))

      %w[com.example.app com.example.app.helper].each do |matching_bundle_id|
        expect(SystemCommand).to receive(:run)
          .with(*osascript("app.running()", matching_bundle_id, print_stderr: true))
          .and_return(running_result(false))
      end

      artifact.uninstall_quit("com.example.app*")
    end
  end

  describe "#uninstall_signal" do
    subject(:artifact) { cask.artifacts.find { |a| a.is_a?(described_class) } }

    let(:fake_system_command) { NeverSudoSystemCommand }
    let(:cask) { Cask::CaskLoader.from_path(cask_path("with-uninstall-signal-wildcard")) }

    before do
      allow(User.current).to receive(:gui?).and_return(true)
      allow(artifact).to receive(:sleep).with(3)
      allow(Cask::Artifact::AbstractUninstall).to receive(:owner_uid).and_return(Process.uid)
    end

    it "does not signal processes owned by other users" do
      allow(artifact).to receive(:running_bundle_ids).and_return(["my.fancy.package"])
      allow(artifact).to receive(:running_processes).with("my.fancy.package")
                                                    .and_return([[123, 0, "my.fancy.package"],
                                                                 [456, 0, "my.fancy.package"]])
      allow(Cask::Artifact::AbstractUninstall).to receive(:owner_uid).with(123).and_return(Process.uid + 1)

      expect(Process).to receive(:kill).with("TERM", 456)

      artifact.uninstall_phase(command: fake_system_command)
    end

    it "does not signal processes whose owner cannot be determined" do
      allow(artifact).to receive(:running_bundle_ids).and_return(["my.fancy.package"])
      allow(artifact).to receive(:running_processes).with("my.fancy.package")
                                                    .and_return([[123, 0, "my.fancy.package"]])
      allow(Cask::Artifact::AbstractUninstall).to receive(:owner_uid).with(123).and_return(nil)

      expect(Process).not_to receive(:kill)

      artifact.uninstall_phase(command: fake_system_command)
    end

    it "does not signal the application hosting the `brew` process", :aggregate_failures do
      allow(artifact).to receive(:running_processes).with("my.fancy.package")
                                                    .and_return([[123, 0, "my.fancy.package"]])
      allow(artifact).to receive(:running_bundle_ids).and_return(["my.fancy.package"])
      allow(Cask::Artifact::AbstractUninstall).to receive(:ancestor_bundle_ids).and_return(["my.fancy.package"])

      expect(Process).not_to receive(:kill)

      expect { artifact.uninstall_phase(command: fake_system_command) }
        .to output(/Skipping signalling application 'my.fancy.package'/).to_stderr
    end

    it "signals the running processes of every application matching a wildcard", :aggregate_failures do
      allow(artifact).to receive(:running_bundle_ids)
        .and_return(["my.fancy.package", "my.fancy.package.helper", "my.other.package"])
      allow(artifact).to receive(:running_processes).with("my.fancy.package")
                                                    .and_return([[123, 0, "my.fancy.package"]])
      allow(artifact).to receive(:running_processes).with("my.fancy.package.helper")
                                                    .and_return([[456, 0, "my.fancy.package.helper"]])

      expect(Process).to receive(:kill).with("TERM", 123)
      expect(Process).to receive(:kill).with("TERM", 456)

      artifact.uninstall_phase(command: fake_system_command)
    end

    it "looks for no processes when a wildcard matches no running application" do
      allow(artifact).to receive(:running_bundle_ids).and_return(["my.other.package"])

      expect(artifact).not_to receive(:running_processes)

      artifact.uninstall_phase(command: fake_system_command)
    end

    context "when finding processes with launchctl" do
      subject(:artifact) { described_class.new(cask, signal: ["TERM", "my.fancy.package.app"]) }

      before do
        launchctl_list = <<~EOS
          PID\tStatus\tLabel
          123\t0\tmy.fancy.package.app
          456\t0\tapplication.my.fancy.package.app.12.34
          -\t0\tmy.fancy.package.app.56
          789\t0\tmy.fancy.package.application
        EOS
        allow(SystemCommand).to receive(:run)
          .with("/bin/launchctl", hash_including(args: ["list"], must_succeed: true))
          .and_return(instance_double(SystemCommand::Result, stdout: launchctl_list))
      end

      it "signals only the running jobs of the application" do
        expect(Process).to receive(:kill).with("TERM", 123, 456)

        artifact.uninstall_phase(command: fake_system_command)
      end

      it "warns when it is not permitted to signal the processes" do
        allow(Process).to receive(:kill).with("TERM", 123, 456).and_raise(Errno::EPERM)

        expect { artifact.uninstall_phase(command: fake_system_command) }
          .to output(/Failed to kill my\.fancy\.package\.app PIDs 123, 456 with signal TERM: Operation not permitted/)
          .to_stderr
      end
    end
  end

  describe "#to_h" do
    it "returns the directives with signals grouped into pairs" do
      artifact = described_class.new(Cask::CaskLoader.from_path(cask_path("with-uninstall-quit")),
                                     quit: "my.fancy.package.app", signal: ["TERM", "my.fancy.package.app"])

      expect(artifact.to_h).to eq(quit: "my.fancy.package.app", signal: [["TERM", "my.fancy.package.app"]])
    end
  end

  describe "#summarize" do
    it "lists every value of each directive" do
      artifact = described_class.new(Cask::CaskLoader.from_path(cask_path("with-uninstall-quit")),
                                     quit: "my.fancy.package.app", delete: ["/first", "/second"])

      expect(artifact.summarize).to eq(':quit => "my.fancy.package.app", :delete => "/first", :delete => "/second"')
    end
  end

  describe ".ancestor_bundle_ids" do
    let(:klass) { Cask::Artifact::AbstractUninstall }
    let(:pid) { Process.pid }

    before do
      allow(klass).to receive(:ancestor_bundle_ids).and_call_original
      klass.ancestor_bundle_ids = nil
    end

    after { klass.ancestor_bundle_ids = nil }

    def stub_process_tree(tree)
      allow(klass).to receive(:parent_pid) { |child| tree[child] }
    end

    it "resolves the bundle IDs of the processes between brew and launchd", :aggregate_failures do
      stub_process_tree({ pid => 300, 300 => 200, 200 => 1 })
      expect(klass).to receive(:bundle_identifier_for_pid).with(pid).ordered.and_return(nil)
      expect(klass).to receive(:bundle_identifier_for_pid).with(300).ordered.and_return(nil)
      expect(klass).to receive(:bundle_identifier_for_pid).with(200).ordered.and_return("com.example.terminal")

      expect(klass.ancestor_bundle_ids).to eq ["com.example.terminal"]
    end

    it "stops walking when a parent cannot be resolved", :aggregate_failures do
      stub_process_tree({ pid => 300 })
      expect(klass).to receive(:bundle_identifier_for_pid).with(pid).ordered.and_return(nil)
      expect(klass).to receive(:bundle_identifier_for_pid).with(300).ordered.and_return("com.example.terminal")

      expect(klass.ancestor_bundle_ids).to eq ["com.example.terminal"]
    end

    it "stops walking when the process tree loops back on itself", :aggregate_failures do
      stub_process_tree({ pid => 300, 300 => 200, 200 => 300 })
      expect(klass).to receive(:bundle_identifier_for_pid).exactly(3).times.and_return(nil)

      expect(klass.ancestor_bundle_ids).to be_empty
    end

    it "looks up the ancestry once for each brew invocation", :aggregate_failures do
      stub_process_tree({ pid => 300, 300 => 1 })
      allow(klass).to receive(:bundle_identifier_for_pid).and_return("com.example.terminal")

      klass.ancestor_bundle_ids
      expect(klass).not_to receive(:parent_pid)
      expect(klass).not_to receive(:bundle_identifier_for_pid)

      expect(klass.ancestor_bundle_ids).to eq %w[com.example.terminal com.example.terminal]
    end
  end

  describe "#bundle_ids_to_reopen" do
    subject(:artifact) { cask.artifacts.find { |a| a.is_a?(described_class) } }

    let(:fake_system_command) { NeverSudoSystemCommand }
    let(:cask) { Cask::CaskLoader.from_path(cask_path("with-uninstall-quit")) }
    let(:bundle_id) { "my.fancy.package.app" }

    before { allow(User.current).to receive(:gui?).and_return true }

    it "tracks a successfully quit app during upgrade" do
      allow(artifact).to receive(:running?).with(bundle_id).and_return(true, false)
      allow(artifact).to receive(:quit).with(bundle_id)
                                       .and_return(instance_double(SystemCommand::Result, success?: true))

      artifact.uninstall_quit(bundle_id, upgrade: true, command: fake_system_command)

      expect(artifact.bundle_ids_to_reopen).to eq [bundle_id]
    end

    it "tracks an app that has exited when the quit request fails" do
      allow(artifact).to receive(:running?).with(bundle_id).and_return(true, false)
      allow(artifact).to receive(:quit).with(bundle_id)
                                       .and_return(instance_double(SystemCommand::Result, success?: false))

      artifact.uninstall_quit(bundle_id, upgrade: true, command: fake_system_command)

      expect(artifact.bundle_ids_to_reopen).to eq [bundle_id]
    end

    it "does not track during regular uninstall" do
      allow(artifact).to receive(:running?).with(bundle_id).and_return(true, false)
      allow(artifact).to receive(:quit).with(bundle_id)
                                       .and_return(instance_double(SystemCommand::Result, success?: true))

      artifact.uninstall_quit(bundle_id, upgrade: false, command: fake_system_command)

      expect(artifact.bundle_ids_to_reopen).to be_empty
    end

    context "when quit times out" do
      before do
        allow(artifact).to receive(:running?).with(bundle_id).and_return(true)
        allow(artifact).to receive(:quit).with(bundle_id)
                                         .and_return(instance_double(SystemCommand::Result, success?: false))
        allow(Timeout).to receive(:timeout).and_raise(Timeout::Error)
      end

      it "does not track", :aggregate_failures do
        expect { artifact.uninstall_quit(bundle_id, upgrade: true, command: fake_system_command) }
          .to output(/did not quit/).to_stderr

        expect(artifact.bundle_ids_to_reopen).to be_empty
      end
    end
  end

  describe "#post_uninstall_phase" do
    context "when using :rmdir" do
      let(:artifact) { cask.artifacts.find { |a| a.is_a?(described_class) } }
      let(:cask) { Cask::CaskLoader.from_path(cask_path("with-uninstall-rmdir")) }
      let(:empty_directory) { Pathname.new("#{TEST_TMPDIR}/empty_directory_path") }
      let(:empty_directory_tree) { empty_directory.join("nested", "empty_directory_path") }
      let(:ds_store) { empty_directory.join(".DS_Store") }

      before do
        empty_directory_tree.mkpath
        FileUtils.touch ds_store
      end

      after do
        FileUtils.rm_rf empty_directory
      end

      it "is supported", :aggregate_failures do
        expect(empty_directory_tree).to exist
        expect(ds_store).to exist

        artifact.post_uninstall_phase(command: NeverSudoSystemCommand)

        expect(ds_store).not_to exist
        expect(empty_directory).not_to exist
      end
    end
  end
end
