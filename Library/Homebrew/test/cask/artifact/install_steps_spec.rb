# typed: true
# frozen_string_literal: true

RSpec.describe Cask::Artifact::AbstractInstallSteps, :cask do
  before do
    allow(Sandbox).to receive_messages(available?: false, avoid_nested_sandboxing?: false)
  end

  let(:original_home) { mktmpdir }
  let(:cask) do
    Cask::Cask.new("with-install-steps") do
      version "1.2.3"
      sha256 :no_check
      url "file://#{TEST_FIXTURE_DIR}/cask/container.zip"

      preflight_steps do
        mkdir_p "Prepared"
        set_permissions "Prepared", "0755"
        touch "Prepared/touched"
      end

      postflight_steps do
        move "move-source", "Prepared/moved"
        symlink "Prepared/moved", "PreparedLink", source_base: :relative, remove_on_uninstall: true
        run "/usr/bin/true"
      end

      uninstall_preflight_steps do
        mkdir_p "UninstallPrepared"
        touch "UninstallPrepared/touched"
      end

      uninstall_postflight_steps do
        move_contents "UninstallPrepared", "UninstallMoved"
      end
    end
  end

  sig { params(token: String, block: T.proc.bind(Cask::DSL).void).returns(Cask::Cask) }
  def steps_cask(token, &block)
    Cask::Cask.new(token) do
      version "1.2.3"
      sha256 :no_check
      url "file://#{TEST_FIXTURE_DIR}/cask/container.zip"
      instance_exec(&block)
    end
  end

  sig {
    params(token: String,
           block: T.proc.bind(Homebrew::InstallSteps::DSL).params(dsl: Homebrew::InstallSteps::DSL).void).returns(Cask::Cask)
  }
  def postflight_cask(token, &block)
    steps_cask(token) { postflight_steps(&block) }
  end

  def prepare_sandbox(cask)
    sandbox = instance_double(Sandbox).as_null_object
    cask.staged_path.mkpath
    cask.config_path.dirname.mkpath
    allow(Sandbox).to receive_messages(available?: true, new: sandbox)
    allow(sandbox).to receive(:allow_write_path)
    allow(Sandbox).to receive(:with_preserved_brew_file).and_yield
    sandbox
  end

  def expect_install_sandbox(cask, network_access_allowed:)
    sandbox = prepare_sandbox(cask)
    expect(sandbox).to receive(:add_install_hook_rules).with(network_access_allowed:)
    sandbox
  end

  context "with staged files and a configuration directory" do
    let(:installer) { Cask::Installer.new(cask, command: NeverSudoSystemCommand) }

    before do
      cask.staged_path.mkpath
      cask.config_path.dirname.mkpath
      (cask.staged_path/"move-source").write "moved"

      previous_umask = File.umask(077)
      begin
        installer.install_artifacts
      ensure
        File.umask(previous_umask)
      end
    end

    it "prepares files with the requested permissions", :aggregate_failures do
      expect(cask.staged_path/"Prepared").to be_a_directory
      expect((cask.staged_path/"Prepared").stat.mode & 0777).to eq(0755)
      expect(cask.staged_path/"Prepared/touched").to exist
      expect(cask.staged_path/"Prepared/moved").to exist
      expect(cask.staged_path/"PreparedLink").to be_a_symlink
    end

    it "runs structured uninstall steps", :aggregate_failures do
      installer.uninstall_artifacts
      expect(cask.staged_path/"PreparedLink").not_to exist
      expect(cask.staged_path/"UninstallMoved/touched").to exist
    end
  end

  it "omits cask command output defaults" do
    artifact = cask.artifacts.find { |candidate| candidate.is_a?(Cask::Artifact::PostflightSteps) }
    run_step = artifact.steps.find { |step| step["type"] == "run" }

    expect(run_step).not_to include("print_stdout", "suppress_stderr", "writable_paths", "network_access")
  end

  context "with sandboxed install steps" do
    let(:cask) do
      postflight_cask("with-sandboxed-install-steps") do
        touch "Library/Application Support/cask-home-state", base: :home
        run "helper", args: ["/"], base: :staged_path, writable_paths: ["/Library/Example"]
        run "/usr/bin/true"
      end
    end

    let(:sandbox) { expect_install_sandbox(cask, network_access_allowed: false) }

    let(:installer) { Cask::Installer.new(cask, command: NeverSudoSystemCommand) }

    before do
      ENV["HOME"] = original_home.to_s
      allow(sandbox).to receive(:run)
      (cask.staged_path/"helper").write <<~SH
        #!/bin/sh
        touch "#{cask.staged_path}/sandbox-ran"
      SH
      (cask.staged_path/"helper").chmod 0755
    end

    it "limits writes to the requested paths", :aggregate_failures do
      [cask.caskroom_path, Pathname("/Library/Example"), original_home/"Library/Application Support"].each do |path|
        expect(sandbox).to receive(:allow_write_path).with(path)
      end
      expect(sandbox).not_to receive(:allow_write_path).with(Pathname("/"))
      installer.install_artifacts
    end

    it "preserves the brew file and allows reading application support", :aggregate_failures do
      expect(Sandbox).to receive(:with_preserved_brew_file).and_yield
      expect(sandbox).to receive(:allow_read).with(path: original_home/"Library/Application Support", type: :subpath)
      installer.install_artifacts
    end

    context "with a complete sandbox payload" do
      let(:invocations) { [] }

      before do
        allow(sandbox).to receive(:run) do |*args, **|
          invocations << [args, JSON.parse(File.binread(args.fetch(-2)))]
          Utils.safe_fork { exec(*args.map(&:to_s)) }
        end
        installer.install_artifacts
      end

      it "runs the complete step block once", :aggregate_failures do
        expect(invocations.size).to eq(1)
        args, payload = invocations.fetch(0)
        expect(args).to include(HOMEBREW_LIBRARY_PATH/"cask_artifact.rb")
        expect(payload.fetch("action")).to eq("install_steps")
      end

      it "sandboxes system commands in order", :aggregate_failures do
        _, payload = invocations.fetch(0)
        runs = payload.fetch("steps").select { |step| step["type"] == "run" }
        expect(runs.map { |step| step.dig("command", "path") }).to eq(%w[helper /usr/bin/true])
        expect([cask.staged_path/"sandbox-ran",
                original_home/"Library/Application Support/cask-home-state"]).to all(exist)
      end
    end
  end

  it "allows network access for runs that request it", :aggregate_failures do
    cask = postflight_cask("with-networked-install-step") { run "/usr/bin/true", network_access: true }
    sandbox = expect_install_sandbox(cask, network_access_allowed: true)
    expect(sandbox).to receive(:run)

    Cask::Installer.new(cask, command: NeverSudoSystemCommand).install_artifacts
  end

  context "when install steps may require sudo" do
    def run_with_child_handler(cask, command: NeverSudoSystemCommand)
      sandbox = prepare_sandbox(cask)
      allow(sandbox).to receive(:run) { |*_, child_message_handler:, **| yield child_message_handler }
      Cask::Installer.new(cask, command:).install_artifacts
    end

    def request_step(handler, index)
      request = JSON.generate("type" => Homebrew::InstallSteps::Runner::PRIVILEGED_STEP_REQUEST, "index" => index)
      expect(handler.call(request)).to eq(Homebrew::InstallSteps::Runner::PRIVILEGED_STEP_SUCCEEDED)
    end

    context "with privileged preflight and postflight steps" do
      let(:cask) do
        steps_cask("with-parent-privileged-install-steps") do
          preflight_steps do
            run "/usr/bin/true", sudo: true
          end

          postflight_steps do
            run "/usr/bin/true", sudo: true
          end
        end
      end

      let(:command) { class_double(SystemCommand) }

      let!(:parent_pid) { Process.pid }

      before do
        sandbox = prepare_sandbox(cask)
        allow(sandbox).to receive(:run)
          .with(any_args, hash_including(passthrough_stdin: false)) do |*args, child_message_handler:, **|
          Utils.safe_fork(child_message_handler:) { exec(*args.map(&:to_s)) }
        end
      end

      it "runs privileged steps from separate sandbox phases in the parent process", :aggregate_failures do
        expect(command).to receive(:run).twice do |_, sudo:, **|
          expect(sudo).to be(true)
          expect(Process.pid).to eq(parent_pid)
        end
        Cask::Installer.new(cask, command:).install_artifacts
      end
    end

    context "for steps that are not privileged" do
      let(:test_cask) do
        postflight_cask("with-invalid-parent-step-request") do
          touch "unprivileged"
          run "/usr/bin/true", sudo: true
        end
      end

      before do
        sandbox = prepare_sandbox(test_cask)
        allow(sandbox).to receive(:run) do |*_, child_message_handler:, **|
          child_message_handler.call(
            JSON.generate("type" => Homebrew::InstallSteps::Runner::PRIVILEGED_STEP_REQUEST, "index" => 0),
          )
        end
      end

      it "rejects requests" do
        expect { Cask::Installer.new(test_cask, command: NeverSudoSystemCommand).install_artifacts }
          .to raise_error(ArgumentError, "Cask install step 0 is not privileged.")
      end
    end

    context "with invalid child messages" do
      let(:cask) { postflight_cask("with-non-request-child-messages") { run "/usr/bin/true", sudo: true } }

      test_each(["not JSON", "null", "5", "[1]", "true", "{}", '{"type":"other"}']) do |message|
        it "rejects #{message.inspect}" do
          run_with_child_handler(cask) do |handler|
            expect { handler.call(message) }.to raise_error(ArgumentError, "Invalid privileged cask child message.")
          end
        end
      end
    end

    context "with an invalid privileged step index" do
      let(:test_cask) { postflight_cask("with-invalid-parent-step-index") { run "/usr/bin/true", sudo: true } }

      before do
        sandbox = prepare_sandbox(test_cask)
        allow(sandbox).to receive(:run) do |*_, child_message_handler:, **|
          child_message_handler.call(
            JSON.generate("type" => Homebrew::InstallSteps::Runner::PRIVILEGED_STEP_REQUEST, "index" => "0"),
          )
        end
      end

      it "rejects the step index" do
        expect { Cask::Installer.new(test_cask, command: NeverSudoSystemCommand).install_artifacts }
          .to raise_error(ArgumentError, 'Invalid privileged cask install step index: "0"')
      end
    end

    context "with an out-of-range privileged step index" do
      let(:test_cask) { postflight_cask("with-out-of-range-parent-step-index") { run "/usr/bin/true", sudo: true } }

      before do
        sandbox = prepare_sandbox(test_cask)
        allow(sandbox).to receive(:run) do |*_, child_message_handler:, **|
          child_message_handler.call(
            JSON.generate("type" => Homebrew::InstallSteps::Runner::PRIVILEGED_STEP_REQUEST, "index" => 99),
          )
        end
      end

      it "rejects the index" do
        expect { Cask::Installer.new(test_cask, command: NeverSudoSystemCommand).install_artifacts }
          .to raise_error(IndexError)
      end
    end

    context "with a replayed privileged step" do
      let(:cask) { postflight_cask("with-replayed-parent-step-request") { run "/usr/bin/true", sudo: true } }

      let(:command) { class_double(SystemCommand) }

      it "rejects the second request", :aggregate_failures do
        expect(command).to receive(:run).once
        expect do
          run_with_child_handler(cask, command:) { |handler| 2.times { request_step(handler, 0) } }
        end.to raise_error(ArgumentError, "Privileged cask install steps must be requested in order.")
      end
    end

    context "with a guarded privileged step" do
      let(:cask) do
        postflight_cask("with-guarded-parent-step-request") do
          if_path_exists "missing" do
            run "/usr/bin/true", sudo: true
          end
        end
      end

      let(:command) { class_double(SystemCommand) }

      it "re-evaluates the guard in the parent", :aggregate_failures do
        expect(command).not_to receive(:run)
        run_with_child_handler(cask, command:) { |handler| request_step(handler, 0) }
      end
    end

    context "with two privileged steps sharing a guard" do
      let(:guard_path) { mktmpdir/"guard" }

      let(:cask) do
        path = guard_path
        postflight_cask("with-shared-guard-parent-step-requests") do
          unless_path_exists path do
            run "/usr/bin/true", sudo: true
            run "/usr/bin/true", sudo: true
          end
        end
      end

      it "preserves parent guard snapshots across privileged step requests", :aggregate_failures do
        command = class_double(SystemCommand)
        expect(command).to receive(:run).twice { guard_path.mkpath }
        run_with_child_handler(cask, command:) { |handler| 2.times { |index| request_step(handler, index) } }
      end
    end

    context "when a privileged step has no parent message channel" do
      let(:test_cask) { postflight_cask("without-parent-message-channel") { run "/usr/bin/true", sudo: true } }

      before do
        sandbox = prepare_sandbox(test_cask)
        allow(sandbox).to receive(:run) do |*args, **|
          Utils.safe_fork { exec(*args.map(&:to_s)) }
        end
      end

      it "fails clearly" do
        expect { Cask::Installer.new(test_cask, command: NeverSudoSystemCommand).install_artifacts }
          .to raise_error(RuntimeError, /Privileged cask install step 0 requires a parent message channel/)
      end
    end

    context "when a parent-side privileged step fails" do
      let!(:test_cask) do
        postflight_cask("with-failing-parent-privileged-install-step") { run "/usr/bin/false", sudo: true }
      end

      let!(:command) { class_double(SystemCommand) }

      before do
        sandbox = prepare_sandbox(test_cask)
        allow(sandbox).to receive(:run) do |*args, child_message_handler:, **|
          Utils.safe_fork(child_message_handler:) { exec(*args.map(&:to_s)) }
        end
        allow(command).to receive(:run).and_raise("parent privileged step failed")
      end

      it "preserves the error" do
        expect { Cask::Installer.new(test_cask, command:).install_artifacts }
          .to raise_error(RuntimeError, "parent privileged step failed")
      end
    end

    # `checked: false` because `Homebrew::InstallSteps::DSL` undefines `is_a?`.
    test_each_hash({
      "an explicitly privileged command" => proc do
        T.bind(self, Homebrew::InstallSteps::DSL, checked: false)
        run "/usr/bin/true", sudo: true
      end,
      "a conditionally privileged step"  => proc do
        T.bind(self, Homebrew::InstallSteps::DSL, checked: false)
        remove "/usr/local/example", sudo: :if_needed
      end,
      "an ownership step"                => proc do
        T.bind(self, Homebrew::InstallSteps::DSL, checked: false)
        set_ownership "/usr/local/example"
      end,
      "a keychain certificate step"      => proc do
        T.bind(self, Homebrew::InstallSteps::DSL, checked: false)
        delete_keychain_certificates "Example"
      end,
    }) do |description, step|
      context "with #{description}" do
        let(:cask) { steps_cask("with-sandboxed-sudo-install-steps") { postflight_steps(&step) } }

        let(:sandbox) { prepare_sandbox(cask) }

        it "routes the step to the parent process" do
          aggregate_failures do
            expect(sandbox).not_to receive(:allow_process_exec)
            expect(sandbox).to receive(:run).with(any_args, passthrough_stdin:     false,
                                                            child_message_handler: an_instance_of(Proc))
            Cask::Installer.new(cask, command: NeverSudoSystemCommand).install_artifacts
          end
        end
      end
    end
  end

  context "with matching steps during migration" do
    let(:test_cask) do
      steps_cask("with-install-steps-bridge") do
        preflight_steps { touch "steps-ran" }

        preflight do
          raise "preflight steps did not run first" unless (staged_path/"steps-ran").exist?

          FileUtils.touch staged_path/"ruby-block-ran"
        end
      end
    end

    before do
      ENV["HOMEBREW_DEVELOPER"] = nil
      Homebrew.raise_deprecation_exceptions = false

      test_cask.staged_path.mkpath
    end

    it "runs the flight block after the steps" do
      test_cask.config_path.dirname.mkpath

      Cask::Installer.new(test_cask, command: NeverSudoSystemCommand).install_artifacts

      expect([test_cask.staged_path/"ruby-block-ran", test_cask.staged_path/"steps-ran"]).to all(exist)
    end
  end

  context "when deleting keychain certificates during uninstall" do
    let(:cert_cask) do
      Cask::Cask.new("with-keychain-cert-uninstall-steps") do
        version "1.2.3"
        sha256 :no_check
        url "file://#{TEST_FIXTURE_DIR}/cask/container.zip"

        uninstall_postflight_steps do
          delete_keychain_certificates "Example"
        end
      end
    end

    let(:command) { class_double(SystemCommand) }

    before do
      cert_cask.staged_path.mkpath
      cert_cask.config_path.dirname.mkpath
    end

    it "skips deleting keychain certificates during upgrade" do
      expect(command).not_to receive(:run!)

      Cask::Installer.new(cert_cask, command:, upgrade: true).uninstall_artifacts(successor: cert_cask)
    end

    it "skips deleting keychain certificates during reinstall without zap" do
      expect(command).not_to receive(:run!)

      Cask::Installer.new(cert_cask, command:, reinstall: true).uninstall_artifacts(successor: cert_cask)
    end

    context "when upgrade runs" do
      let(:preflight_cert_cask) do
        Cask::Cask.new("with-preflight-keychain-cert-uninstall-steps") do
          version "1.2.3"
          sha256 :no_check
          url "file://#{TEST_FIXTURE_DIR}/cask/container.zip"

          uninstall_preflight_steps { delete_keychain_certificates "Example" }
        end
      end

      it "skips deleting keychain certificates in uninstall_preflight_steps" do
        preflight_cert_cask.staged_path.mkpath
        preflight_cert_cask.config_path.dirname.mkpath

        expect(command).not_to receive(:run!)

        Cask::Installer.new(preflight_cert_cask, command:, upgrade: true)
                       .uninstall_artifacts(successor: preflight_cert_cask)
      end
    end

    it "does not spawn a sandbox when all uninstall steps are skipped during upgrade" do
      sandbox = instance_double(Sandbox)
      allow(Sandbox).to receive_messages(available?: true, new: sandbox)

      expect(sandbox).not_to receive(:run)

      Cask::Installer.new(cert_cask, command:, upgrade: true).uninstall_artifacts(successor: cert_cask)
    end

    it "deletes keychain certificates during uninstall" do
      expect(command).to receive(:run!)
        .with("/usr/bin/security", args: ["find-certificate", "-a", "-c", "Example", "-Z"],
                                   sudo: true, print_stderr: true)
        .and_return(instance_double(SystemCommand::Result, stdout: ""))

      Cask::Installer.new(cert_cask, command:).uninstall_artifacts
    end

    it "deletes keychain certificates during reinstall with zap" do
      expect(command).to receive(:run!)
        .with("/usr/bin/security", args: ["find-certificate", "-a", "-c", "Example", "-Z"],
                                   sudo: true, print_stderr: true)
        .and_return(instance_double(SystemCommand::Result, stdout: ""))

      Cask::Installer.new(cert_cask, command:, reinstall: true).uninstall_artifacts
    end

    context "with both privileged and unprivileged uninstall steps" do
      let(:mixed_cask) do
        Cask::Cask.new("with-mixed-uninstall-steps") do
          version "1.2.3"
          sha256 :no_check
          url "file://#{TEST_FIXTURE_DIR}/cask/container.zip"

          uninstall_postflight_steps do
            delete_keychain_certificates "Example"
            run "/usr/bin/true", sudo: true
          end
        end
      end

      before do
        sandbox = instance_double(Sandbox).as_null_object
        mixed_cask.staged_path.mkpath
        mixed_cask.config_path.dirname.mkpath

        allow(Sandbox).to receive_messages(available?: true, new: sandbox)
        allow(sandbox).to receive(:allow_write_path)
        allow(Sandbox).to receive(:with_preserved_brew_file).and_yield
        allow(sandbox).to receive(:run) do |*args, child_message_handler:, **|
          Utils.safe_fork(child_message_handler:) { exec(*args.map(&:to_s)) }
        end
      end

      it "keeps sandboxed privileged step indices aligned when skipping keychain certificate deletion" do
        expect(command).to receive(:run).with("/usr/bin/true", hash_including(sudo: true)).once

        Cask::Installer.new(mixed_cask, command:, upgrade: true).uninstall_artifacts(successor: mixed_cask)
      end
    end
  end
end
