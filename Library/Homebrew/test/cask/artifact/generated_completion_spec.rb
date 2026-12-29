# typed: true
# frozen_string_literal: true

RSpec.describe Cask::Artifact::GeneratedCompletion, :cask do
  let(:staged_path) { Pathname(Dir.mktmpdir) }

  let(:cask) do
    Cask::Cask.new("test-generated-completion") do
      version "1.0"
      sha256 :no_check
      url "file:///dev/null"
      generate_completions_from_executable "bin/foo", "completions",
                                           shells: [:bash, :zsh, :fish, :pwsh]
    end
  end

  def stub_completion_sandbox
    allow(Sandbox).to receive(:available?).and_return(true)
    allow(Sandbox).to receive(:new) do
      instance_double(Sandbox, protect_homebrew_state: nil).tap do |sandbox|
        allow(sandbox).to receive_messages(allow_read: nil, add_install_hook_rules: nil, allow_write_path: nil)
        allow(sandbox).to receive(:run) do |*args, **|
          yield args if block_given?
          run_sandboxed_payload(args)
        end
      end
    end
  end

  def run_sandboxed_payload(args)
    Utils.safe_fork { exec(*args.map(&:to_s)) }
  end

  before do
    allow(Sandbox).to receive(:avoid_nested_sandboxing?).and_return(false)
    allow(Sandbox).to receive(:with_preserved_brew_file).and_yield
    allow(cask).to receive(:staged_path).and_return(staged_path)
    (staged_path/"bin").mkpath
    (staged_path/"bin/foo").write("#!/bin/sh\necho \"$SHELL completion\"")
    (staged_path/"bin/foo").chmod(0755)
  end

  after do
    FileUtils.rm_rf(staged_path)
  end

  describe "::from_args" do
    it "rejects shells it cannot generate completions for" do
      expect { described_class.from_args(cask, "bin/foo", shells: [:bash, :tcsh]) }
        .to raise_error(Cask::CaskInvalidError, /does not support shell\(s\): tcsh/)
    end
  end

  describe "#summarize" do
    it "lists the commands, base name and shells" do
      expect(cask.artifacts.grep(described_class).first.summarize)
        .to eq("bin/foo completions (base_name: foo, shells: bash, zsh, fish, pwsh)")
    end
  end

  describe "#install_phase" do
    let(:sandbox) { instance_double(Sandbox, protect_homebrew_state: nil, allow_read: nil, allow_write_path: nil) }

    context "with all supported shells" do
      before do
        artifact = cask.artifacts.grep(described_class).first

        allow(Sandbox).to receive_messages(available?: true, new: sandbox)
        allow(sandbox).to receive(:add_install_hook_rules)
        allow(sandbox).to receive(:run) { |*args, **| run_sandboxed_payload(args) }

        artifact.install_phase
      end

      let(:completions) do
        {
          cask.config.bash_completion/"foo"      => "bash",
          cask.config.zsh_completion/"_foo"      => "zsh",
          cask.config.fish_completion/"foo.fish" => "fish",
          cask.config.pwsh_completion/"_foo.ps1" => "pwsh",
        }
      end

      it "generates completion scripts", :aggregate_failures do
        completions.each do |path, shell|
          expect(path).to be_a_file
          expect(path.read).to eq("#{shell} completion\n")
        end
      end
    end

    context "with sandbox support" do
      let(:artifact) { cask.artifacts.grep(described_class).first }

      let(:homes) { [] }

      before do
        allow(Sandbox).to receive(:available?).and_return(true)
        allow(sandbox).to receive(:add_install_hook_rules)
        allow(sandbox).to receive(:run) do |*args, **|
          homes << Pathname(args.grep(/^HOME=/).first.delete_prefix("HOME="))
          run_sandboxed_payload(args)
        end
      end

      it "protects Homebrew after setting rules without network access", :aggregate_failures do
        expect(Sandbox).to receive(:new).once.and_return(sandbox)
        expect(sandbox).to receive(:add_install_hook_rules).with(network_access_allowed: false).ordered
        expect(sandbox).to receive(:protect_homebrew_state).ordered
        expect(sandbox).to receive(:run).ordered
        artifact.install_phase
      end

      it "allows reading the staged path and cleans up the temporary home", :aggregate_failures do
        allow(Sandbox).to receive(:new).and_return(sandbox)
        expect(sandbox).to receive(:allow_read).with(path: staged_path, type: :subpath)
        artifact.install_phase
        expect(homes.uniq.length).to eq(1)
        expect(homes).to all(satisfy { |home| !home.exist? })
      end
    end

    context "with sandboxed completions" do
      let(:captured_payload) do
        artifact = cask.artifacts.grep(described_class).first
        captured_payload = T.let({}, T::Hash[String, T.untyped])

        allow(Sandbox).to receive_messages(available?: true, new: sandbox)
        allow(sandbox).to receive(:add_install_hook_rules)
        allow(sandbox).to receive(:run) do |*args, **|
          captured_payload = JSON.parse(File.binread(args.fetch(-2)))
        end

        artifact.install_phase
        captured_payload
      end

      it "suppresses command stderr" do
        expect(captured_payload.fetch("completions")).to all(include("print_stderr" => false))
      end
    end

    context "without sandbox support" do
      let(:artifact) { cask.artifacts.grep(described_class).first }

      let(:completion) do
        receive(:generate_completion_output).with(any_args, print_stderr: false)
                                            .exactly(4)
                                            .times { |_, _, env, **| "#{env.fetch("SHELL")} completion\n" }
      end

      before { allow(Sandbox).to receive(:available?).and_return(false) }

      it "suppresses completion command stderr", :aggregate_failures do
        expect(Utils::ShellCompletion).to completion
        artifact.install_phase
        expect((cask.config.bash_completion/"foo").read).to eq("bash completion\n")
      end
    end

    context "when generation fails for one shell without sandbox support" do
      before { allow(Sandbox).to receive(:available?).and_return(false) }

      it "warns and continues generating other shells", :aggregate_failures do
        artifact = cask.artifacts.grep(described_class).first
        (staged_path/"bin/foo").write <<~SH
          #!/bin/sh
          [ "$SHELL" = bash ] && exit 1
          echo "$SHELL completion"
        SH

        expect { artifact.install_phase }
          .to output(%r{Failed to generate bash completions from #{staged_path}/bin/foo: }).to_stderr

        expect(cask.config.zsh_completion/"_foo").to be_a_file
      end
    end

    it "refuses to generate completions for an unsupported shell" do
      artifact = described_class.new(cask, ["bin/foo"], base_name: nil, shell_parameter_format: nil, shells: [:tcsh])

      expect { artifact.install_phase }.to raise_error(ArgumentError, "unsupported shell: tcsh")
    end

    context "when generation fails for one shell" do
      it "warns and continues generating other shells", :aggregate_failures do
        artifact = cask.artifacts.grep(described_class).first
        (staged_path/"bin/foo").write <<~SH
          #!/bin/sh
          [ "$SHELL" = bash ] && exit 1
          echo "$SHELL completion"
        SH

        stub_completion_sandbox

        expect { artifact.install_phase }
          .to output(/Failed to generate bash completions/).to_stderr

        expect(cask.config.zsh_completion/"_foo").to be_a_file
      end
    end
  end

  describe "#uninstall_phase" do
    before do
      artifact = cask.artifacts.grep(described_class).first

      cask.config.bash_completion.mkpath
      cask.config.zsh_completion.mkpath
      cask.config.fish_completion.mkpath
      cask.config.pwsh_completion.mkpath
      (cask.config.bash_completion/"foo").write("bash")
      (cask.config.zsh_completion/"_foo").write("zsh")
      (cask.config.fish_completion/"foo.fish").write("fish")
      (cask.config.pwsh_completion/"_foo.ps1").write("pwsh")

      artifact.uninstall_phase(command: NeverSudoSystemCommand)
    end

    it "removes generated completion scripts" do
      expect([
        cask.config.bash_completion/"foo",
        cask.config.zsh_completion/"_foo",
        cask.config.fish_completion/"foo.fish",
        cask.config.pwsh_completion/"_foo.ps1",
      ]).to all(not_to_exist)
    end
  end

  describe "#uninstall_phase when a completion script cannot be removed" do
    it "warns and still removes the other scripts", :aggregate_failures do
      bash_completion = cask.config.bash_completion/"foo"
      zsh_completion = cask.config.zsh_completion/"_foo"
      [bash_completion, zsh_completion].each { |path| path.dirname.mkpath && path.write("completion") }
      allow(Cask::Utils).to receive(:gain_permissions_remove).and_call_original
      allow(Cask::Utils).to receive(:gain_permissions_remove)
        .with(bash_completion, command: NeverSudoSystemCommand)
        .and_raise(Errno::EACCES)

      expect { cask.artifacts.grep(described_class).first.uninstall_phase(command: NeverSudoSystemCommand) }
        .to output(/Failed to remove bash generated completions: Permission denied/).to_stderr

      expect(zsh_completion).not_to exist
    end
  end

  context "with specific shells and format" do
    let(:cask) do
      Cask::Cask.new("test-generated-completion") do
        version "1.0"
        sha256 :no_check
        url "file:///dev/null"
        generate_completions_from_executable "bin/foo", "completions",
                                             shells: [:zsh], shell_parameter_format: :arg, base_name: "bar"
      end
    end

    let(:captured_payload) do
      artifact = cask.artifacts.grep(described_class).first
      captured_payload = T.let({}, T::Hash[String, T.untyped])

      stub_completion_sandbox { |args| captured_payload = JSON.parse(File.binread(args.fetch(-2))) }

      artifact.install_phase
      captured_payload
    end

    it "generates only for the specified shell with the correct format", :aggregate_failures do
      expect(captured_payload.fetch("completions").fetch(0).fetch("shell_parameter")).to eq("--shell=zsh")
      expect(cask.config.zsh_completion/"_bar").to be_a_file
      expect(cask.config.bash_completion/"bar").not_to exist
      expect(cask.config.fish_completion/"bar.fish").not_to exist
      expect(cask.config.pwsh_completion/"_bar.ps1").not_to exist
    end
  end

  context "with string shells" do
    let(:cask) do
      Cask::Cask.new("test-generated-completion") do
        version "1.0"
        sha256 :no_check
        url "file:///dev/null"
        generate_completions_from_executable "bin/foo", "completions",
                                             shells: %w[bash zsh fish pwsh]
      end
    end

    it "normalizes shells to symbols" do
      artifact = cask.artifacts.grep(described_class).first

      expect(artifact.shells).to eq([:bash, :zsh, :fish, :pwsh])
    end
  end
end
