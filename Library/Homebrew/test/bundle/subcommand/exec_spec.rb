# typed: strict
# frozen_string_literal: true

require "bundle"
require "bundle/subcommand/exec"
require "bundle/brewfile"
require "bundle/brew_services"
require "cmd/bundle"
require "sandbox"

RSpec.describe Homebrew::Cmd::Bundle::ExecSubcommand, :no_api do
  sig { params(brewfile: String).void }
  def stub_brewfile(brewfile)
    allow(Homebrew::Bundle::Brewfile).to receive(:read).and_return(Homebrew::Bundle::Dsl.new(StringIO.new(brewfile)))
  end

  before do
    Homebrew::Bundle.reset!
    stub_brewfile("")
    allow(DevelopmentTools).to receive(:needs_compiler_formula?).and_return(false)
    stub_formula_loader formula("pkgconf", url: "pkgconf-1.0")
    ENV.extend(Superenv)
    allow(ENV).to receive(:setup_build_environment)
  end

  describe "#run" do
    it "runs the command in the sandbox requested by the arguments" do
      args = args_for_subcommand(:exec, "/usr/bin/true", sandbox: ".", deny_network?: true)

      expect(Sandbox).to receive(:run_command).with("/usr/bin/true", writable_path: ".", deny_network: true)
      described_class.new(args, context: bundle_subcommand_context(:exec)).run
    end
  end

  describe "::run_external_command" do
    it "starts the preferred shell with a `brew bundle` prompt for `sh`", :aggregate_failures do
      ENV["SHELL"] = "/bin/bash"
      ENV["HOMEBREW_FORCE_API_AUTO_UPDATE"] = "1"
      ENV.delete("HOMEBREW_NO_ENV_HINTS")

      expect(described_class).to receive(:exec)
        .with(a_string_including('BREW_PROMPT_TYPE="brew bundle" /bin/bash --rcfile'))
      expect { described_class.run_external_command("/bin/sh", subcommand: "sh") }
        .to output(/\AThis shell uses Homebrew's build environment\.\n/).to_stdout
      expect(ENV.fetch("HOMEBREW_FORCE_API_AUTO_UPDATE", nil)).to be_nil
    end

    context "with services in a sandbox" do
      it "exits with the status of a failed sandboxed command", :aggregate_failures do
        expect(Sandbox).to receive(:run_command)
          .with("/usr/bin/false", writable_path: ".", deny_network: false)
          .and_raise(ErrorDuringExecution.new(["/usr/bin/false"], status: 3))
        expect(described_class).to receive(:exit!).with(3)

        described_class.run_external_command("/usr/bin/false", services: true, sandbox_path: ".")
      end

      it "exits successfully after a successful sandboxed command", :aggregate_failures do
        expect(Sandbox).to receive(:run_command).with("/usr/bin/true", writable_path: ".", deny_network: false)
        expect(described_class).to receive(:exit!).with(0)

        described_class.run_external_command("/usr/bin/true", services: true, sandbox_path: ".")
      end
    end

    context "when services cannot be stopped, started or restarted" do
      sig { returns(String) }
      def services_info
        [
          { "name" => "nginx", "running" => true, "loaded" => true, "registered" => false },
          { "name" => "httpd", "running" => true },
          { "name" => "caddy", "running" => true, "registered" => true },
        ].to_json
      end

      before do
        nginx = formula("nginx", url: "nginx-1.0")
        prefix = mktmpdir
        FileUtils.touch prefix/"#{nginx.plist_name}.plist"
        conflicts = %w[httpd caddy].map { |name| instance_double(Formula::FormulaConflict, name:) }
        allow(nginx).to receive_messages(any_version_installed?: true, any_installed_prefix: prefix, conflicts:)
        stub_formula_loader(nginx, "nginx")
        stub_brewfile("brew 'nginx'")
        allow(Homebrew::Services::System).to receive(:launchctl?).and_return(true)
        allow(Utils).to receive(:safe_popen_read)
          .with(HOMEBREW_BREW_FILE, "services", "info", "--json", args: %w[nginx httpd caddy])
          .and_return(services_info)
        allow(Homebrew::Bundle::Brew::Services).to receive_messages(stop: false, run: false)
        allow(Homebrew::Bundle::Brew::Services).to receive(:stop).with("caddy", keep: true).and_return(true)
        allow(Kernel).to receive(:system).with("/usr/bin/true").and_return(true)
        allow(described_class).to receive(:exit!)
      end

      it "warns about each failure and still runs the command", :aggregate_failures do
        expect(Kernel).to receive(:system).with("/usr/bin/true")
        expect { described_class.run_external_command("/usr/bin/true", services: true) }.to output(<<~EOS).to_stderr
          Warning: Failed to stop nginx service
          Warning: Failed to stop httpd service
          Warning: Failed to start nginx service
          Warning: Failed to stop nginx service
          Warning: Failed to restart caddy service
        EOS
      end
    end
  end

  describe "::sanitise_paths!" do
    it "unsets temporary directory variables that are not writable", :aggregate_failures do
      writable_directory = mktmpdir.to_s
      ENV["TMPDIR"] = "/nonexistent/tmp"
      ENV["HOMEBREW_TEMP"] = writable_directory

      described_class.sanitise_paths!("/bin/sh")

      expect(ENV.fetch("TMPDIR", nil)).to be_nil
      expect(ENV.fetch("HOMEBREW_TEMP")).to eq(writable_directory)
    end
  end
end
