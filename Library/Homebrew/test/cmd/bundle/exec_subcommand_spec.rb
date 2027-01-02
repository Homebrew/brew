# typed: true
# frozen_string_literal: true

require "bundle"
require "bundle/subcommand/exec"
require "bundle/subcommand/check"
require "bundle/brewfile"
require "bundle/brew_services"
require "cmd/bundle"
require "sandbox"

RSpec.describe Homebrew::Cmd::Bundle::ExecSubcommand do
  context "when a Brewfile is not found" do
    it "raises an error" do
      expect { described_class.run_external_command }.to raise_error(RuntimeError)
    end
  end

  shared_context "when a Brewfile is found" do
    let(:brewfile_contents) { "brew 'openssl'" }

    before do
      allow(Homebrew::Bundle::Brewfile).to receive(:read)
        .and_return(Homebrew::Bundle::Dsl.new(StringIO.new(brewfile_contents)))

      # don't try to load gcc/glibc
      allow(DevelopmentTools).to receive_messages(needs_libc_formula?: false, needs_compiler_formula?: false)

      stub_formula_loader formula("openssl") {
        T.bind(self, T.class_of(Formula))
        url "openssl-1.0"
      }
      stub_formula_loader formula("pkgconf") {
        T.bind(self, T.class_of(Formula))
        url "pkgconf-1.0"
      }
      ENV.extend(Superenv)
      allow(ENV).to receive(:setup_build_environment)
    end
  end

  context "when a Brewfile is found", :no_api do
    include_context "when a Brewfile is found"

    context "with env command" do
      subject(:run_env) { described_class.run_external_command("env", subcommand: "env") }

      it "outputs the environment variables" do
        allow(OS).to receive(:linux?).and_return(true)

        expect { run_env }.to output(/export PATH=".+:\${PATH:-}"/).to_stdout
      end

      it "exports HOMEBREW_INSIDE_BUNDLE" do
        ENV.delete("HOMEBREW_INSIDE_BUNDLE")

        expect { run_env }.to output(/^export HOMEBREW_INSIDE_BUNDLE="1"$/).to_stdout
      end

      it "does not export defaults for formula builds", :every_os do
        allow(ENV).to receive(:setup_build_environment).and_call_original
        allow(ENV).to receive(:homebrew_extra_paths).and_return([])

        defaults = %w[
          BUNDLE_FORCE_RUBY_PLATFORM BUNDLE_VERSION BUNDLE_WITHOUT GOTOOLCHAIN RUSTC_WRAPPER
          OPENSSL_NO_VENDOR MATURIN_NO_INSTALL_RUST HIDAPI_SYSTEM_HIDAPI PYZMQ_NO_BUNDLE SODIUM_INSTALL
          OPAMNODEPEXTS OPAMYES VERSIONER_PERL_VERSION ZERO_AR_DATE am_cv_func_iconv_works
          CGO_ENABLED JEMALLOC_SYS_WITH_LG_PAGE
        ]
        defaults.each { ENV.delete(it) }

        expect { run_env }.to output(exclude(*defaults)).to_stdout
      end
    end

    it "raises if called with a command that's not on the PATH" do
      allow(described_class).to receive_messages(exec: nil, which: nil)
      expect do
        described_class.run_external_command("bundle", "install")
      end.to raise_error(RuntimeError)
    end

    it "prepends the path of the requested command to PATH before running", :aggregate_failures do
      expect(described_class).to receive(:exec).with("bundle", "install").and_return(nil)
      expect(described_class).to receive(:which).twice.and_return(Pathname("/usr/local/bin/bundle"))
      allow(ENV).to receive(:prepend_path).with(any_args).and_call_original
      expect(ENV).to receive(:prepend_path).with("PATH", "/usr/local/bin").once.and_call_original
      described_class.run_external_command("bundle", "install")
    end

    describe "when running a command which exists but is not on the PATH" do
      let(:brewfile_contents) { "brew 'zlib'" }

      before do
        stub_formula_loader formula("zlib") {
          T.bind(self, T.class_of(Formula))
          url "zlib-1.0"
        }
      end

      shared_examples "allows command execution" do |command|
        it "does not raise" do
          allow(described_class).to receive(:exec).with(command).and_return(nil)
          aggregate_failures do
            expect(described_class).not_to receive(:which)
            expect { described_class.run_external_command(command) }.not_to raise_error
          end
        end
      end

      it_behaves_like "allows command execution", "./configure"
      it_behaves_like "allows command execution", "bin/install"
      it_behaves_like "allows command execution", "/Users/admin/Downloads/command"
    end

    describe "when the Brewfile contains rbenv" do
      let(:rbenv_root) { Pathname.new("/tmp/.rbenv") }
      let(:brewfile_contents) { "brew 'rbenv'" }

      before do
        stub_formula_loader formula("rbenv") {
          T.bind(self, T.class_of(Formula))
          url "rbenv-1.0"
        }
        ENV["HOMEBREW_RBENV_ROOT"] = rbenv_root.to_s
      end

      it "prepends the path of the rbenv shims to PATH before running", :aggregate_failures do
        allow(described_class).to receive(:exec).with("/usr/bin/true").and_return(0)
        allow(ENV).to receive(:fetch).with(any_args).and_call_original
        allow(ENV).to receive(:prepend_path).with(any_args).once.and_call_original

        expect(ENV).to receive(:fetch).with("HOMEBREW_RBENV_ROOT", "#{Dir.home}/.rbenv").once.and_call_original
        expect(ENV).to receive(:prepend_path).with("PATH", rbenv_root/"shims").once.and_call_original
        described_class.run_external_command("/usr/bin/true")
      end
    end
  end

  context "when a Brewfile is found with valid command setup", :no_api do
    include_context "when a Brewfile is found"

    before do
      allow(described_class).to receive(:exec).and_return(nil)
      Homebrew::Bundle.reset!
    end

    it "does not raise an error" do
      expect { described_class.run_external_command("bundle", "install") }.not_to raise_error
    end

    context "with an installed VSCode extension" do
      let(:brewfile_contents) { "vscode 'example.extension'" }

      it "executes the command with --check" do
        Homebrew::Bundle::Checker.reset!
        allow(Homebrew::Bundle::VscodeExtension).to receive(:installed_extensions).and_return(["example.extension"])
        expect(described_class).to receive(:exec).with("/usr/bin/true")

        described_class.run_external_command("/usr/bin/true", check: true)
      end
    end

    it "does not raise an error when HOMEBREW_BUNDLE_EXEC_ALL_KEG_ONLY_DEPS is set" do
      ENV["HOMEBREW_BUNDLE_EXEC_ALL_KEG_ONLY_DEPS"] = "1"
      expect { described_class.run_external_command("bundle", "install") }.not_to raise_error
    end

    context "with the check flag" do
      let(:args_classes) { [] }

      before do
        allow(Homebrew::Bundle::Checker).to receive(:check)
          .and_return(Homebrew::Bundle::Checker::CheckResult.new(work_to_be_done: false, errors: []))
        allow(Homebrew::Cmd::Bundle::CheckSubcommand).to receive(:new).and_wrap_original do |original, args, **kwargs|
          original.call(args, **kwargs).tap { |instance| args_classes << [args, instance.args] }
        end
      end

      it "runs check with a real subcommand argument object",
         :aggregate_failures do
        described_class.run_external_command("bundle", "install", check: true)
        expect(args_classes).not_to be_empty
        expect(args_classes).to all(match([
          be_a(Homebrew::Cmd::Bundle::Args), be_a(Homebrew::Cmd::Bundle::CheckSubcommand.args_module)
        ]))
      end
    end

    context "with a formula version in the environment" do
      before do
        openssl_version = "1.1.1"
        ENV["PATH"] = "/opt/homebrew/opt/openssl/bin:/usr/bin:/bin"
        ENV["MANPATH"] = "/opt/homebrew/opt/openssl/man"
        ENV["PKG_CONFIG_PATH"] = "/usr/lib/pkgconfig:/opt/homebrew/opt/openssl/lib/pkgconfig"
        ENV["OPENSSL_DIR"] = "/opt/homebrew/opt/openssl"
        ENV["HOMEBREW_BUNDLE_FORMULA_VERSION_OPENSSL"] = openssl_version
        allow(described_class).to receive(:which).and_return(Pathname("/usr/bin/bundle"))
        described_class.run_external_command("bundle", "install")
      end

      it "uses the configured version", :aggregate_failures do
        expect(ENV.fetch("PATH")).to include("/Cellar/openssl/1.1.1/bin")
        expect(ENV.fetch("MANPATH")).to eq("/opt/homebrew/Cellar/openssl/1.1.1/man")
        expect(ENV.fetch("PKG_CONFIG_PATH"))
          .to eq("/opt/homebrew/Cellar/openssl/1.1.1/lib/pkgconfig:/usr/lib/pkgconfig")
        expect(ENV.fetch("OPENSSL_DIR")).to eq("/opt/homebrew/Cellar/openssl/1.1.1")
      end
    end

    context "with a formula name containing regex metacharacters" do
      let(:brewfile_contents) { "brew 'gtk+3'" }

      before do
        stub_formula_loader formula("gtk+3") {
          T.bind(self, T.class_of(Formula))
          url "gtk+3-3.24.0"
        }
      end

      it "escapes the formula name when replacing opt paths", :aggregate_failures do
        ENV["PKG_CONFIG_PATH"] = "/opt/homebrew/opt/gtk+3/lib/pkgconfig:/usr/lib/pkgconfig"
        ENV["GTK3_DIR"] = "/opt/homebrew/opt/gtk+3"
        ENV["HOMEBREW_BUNDLE_FORMULA_VERSION_GTKX3"] = "3.24.0"
        allow(described_class).to receive(:which).and_return(Pathname("/usr/bin/bundle"))
        described_class.run_external_command("bundle", "install")
        expect(ENV.fetch("PKG_CONFIG_PATH")).to eq(
          "/opt/homebrew/Cellar/gtk+3/3.24.0/lib/pkgconfig:/usr/lib/pkgconfig",
        )
        expect(ENV.fetch("GTK3_DIR")).to eq("/opt/homebrew/Cellar/gtk+3/3.24.0")
      end
    end

    it "is able to run without bundle arguments" do
      allow(described_class).to receive(:exec).with("bundle", "install").and_return(nil)
      expect { described_class.run_external_command("bundle", "install") }.not_to raise_error
    end

    it "runs commands in the requested sandbox" do
      expect(Sandbox).to receive(:run_command)
        .with("/usr/bin/true", writable_path: ".", deny_network: true)

      described_class.run_external_command("/usr/bin/true", sandbox_path: ".", deny_network: true)
    end

    it "raises an exception if called without a command" do
      expect { described_class.run_external_command }.to raise_error(RuntimeError)
    end

    describe "--no-secrets" do
      around do |example|
        original_env = ENV.to_hash
        begin
          example.run
        ensure
          ENV.replace(original_env)
        end
      end

      it "removes sensitive environment variables when requested" do
        ENV["SECRET_TOKEN"] = "password"

        described_class.run_external_command("/usr/bin/true", subcommand: "exec",
                                                              no_secrets: true)

        expect(ENV).not_to have_key("SECRET_TOKEN")
      end

      it "preserves non-sensitive environment variables when removing secrets" do
        ENV["NORMAL_VAR"] = "value"

        described_class.run_external_command("/usr/bin/true", subcommand: "exec",
                                                              no_secrets: true)

        expect(ENV.fetch("NORMAL_VAR")).to eq("value")
      end
    end
  end

  context "when a Brewfile is found --services", :no_api do
    subject(:nginx_formula) do
      nginx = formula("nginx", url: "nginx-1.0")
      allow(nginx).to receive_messages(
        any_version_installed?:   true,
        any_installed_prefix:     HOMEBREW_PREFIX/"opt/nginx",
        plist_name:               "sh.brew.nginx",
        service_name:             "nginx",
        versioned_formulae_names: [],
        conflicts:                [instance_double(Formula::FormulaConflict, name: "httpd")],
        keg_only?:                false,
      )
      nginx
    end

    include_context "when a Brewfile is found"

    let(:brewfile_contents) { "brew 'nginx'\nbrew 'redis'" }

    let(:redis_formula) do
      redis = formula("redis", url: "redis-1.0")
      allow(redis).to receive_messages(
        any_version_installed?:   true,
        any_installed_prefix:     HOMEBREW_PREFIX/"opt/redis",
        plist_name:               "sh.brew.redis",
        service_name:             "redis",
        versioned_formulae_names: ["redis@6.2"],
        conflicts:                [],
        keg_only?:                false,
      )
      redis
    end

    let(:services_info_pre) do
      [
        { "name" => "nginx", "running" => true, "loaded" => true },
        { "name" => "httpd", "running" => true, "loaded" => true },
        { "name" => "redis", "running" => false, "loaded" => false },
        { "name" => "redis@6.2", "running" => true, "loaded" => true, "registered" => true },
      ]
    end

    let(:services_info_post) do
      [
        { "name" => "nginx", "running" => true, "loaded" => true },
        { "name" => "httpd", "running" => false, "loaded" => false },
        { "name" => "redis", "running" => true, "loaded" => true },
        { "name" => "redis@6.2", "running" => false, "loaded" => false, "registered" => true },
      ]
    end

    let(:info_query) do
      receive(:safe_popen_read)
        .with(HOMEBREW_BREW_FILE, "services", "info", "--json", args: ["nginx", "httpd", "redis", "redis@6.2"])
        .and_return(services_info_pre.to_json, services_info_post.to_json)
    end

    before do
      stub_formula_loader(nginx_formula, "nginx")
      stub_formula_loader(redis_formula, "redis")

      pkgconf = formula("pkgconf", url: "pkgconf-1.0")
      stub_formula_loader(pkgconf)
      allow(pkgconf).to receive(:any_version_installed?).and_return(false)

      allow_any_instance_of(Pathname).to receive(:file?).and_return(true)
      allow_any_instance_of(Pathname).to receive(:realpath) { |path| path }

      allow(described_class).to receive(:exit!).and_return(nil)
    end

    def expect_service_actions(actions)
      actions.each do |action, name, options|
        expect(Homebrew::Bundle::Brew::Services).to receive(action).with(name, **options).and_return(true).ordered
      end
    end

    def expect_service_lifecycle(nginx_service_file:, redis_service_file:)
      expect(Utils).to info_query
      # Redis was not running, so only its conflicting service needs to stop.
      expect_service_actions([
        [:stop, "nginx", { keep: true }],
        [:stop, "httpd", { keep: true }],
        [:run, "nginx", { file: nginx_service_file }],
        [:stop, "redis@6.2", { keep: true }],
        [:run, "redis", { file: redis_service_file }],
      ])
      expect(Kernel).to receive(:system).with("/usr/bin/true").and_return(true).ordered
      # Stop new services and restart registered conflicts (httpd was not registered).
      expect_service_actions([
        [:stop, "nginx", { keep: true }],
        [:stop, "redis", { keep: true }],
        [:run, "redis@6.2", {}],
      ])
      described_class.run_external_command("/usr/bin/true", services: true)
    end

    context "with launchctl" do
      before do
        allow(Homebrew::Services::System).to receive(:launchctl?).and_return(true)
      end

      it "handles the service lifecycle in order", :aggregate_failures do
        expect_service_lifecycle(
          nginx_service_file: HOMEBREW_PREFIX/"opt/nginx/sh.brew.nginx.plist",
          redis_service_file: HOMEBREW_PREFIX/"opt/redis/sh.brew.redis.plist",
        )
      end
    end

    context "with systemd" do
      before do
        allow(Homebrew::Services::System).to receive(:launchctl?).and_return(false)
      end

      it "handles the service lifecycle in order", :aggregate_failures do
        expect_service_lifecycle(
          nginx_service_file: HOMEBREW_PREFIX/"opt/nginx/nginx.service",
          redis_service_file: HOMEBREW_PREFIX/"opt/redis/redis.service",
        )
      end
    end
  end

  it "removes Homebrew shims from the command environment" do
    ENV.extend(Superenv)
    ENV["TEST_PATH"] = "/opt/Homebrew/shims/mac/super:/opt/bin"
    described_class.sanitise_paths!("/bin/sh")
    expect(ENV.fetch("TEST_PATH")).to eq("/opt/bin")
  end
end
