# typed: true
# frozen_string_literal: true

require "diagnostic"

RSpec.describe Homebrew::EnvConfig do
  sig { returns(T.class_of(Homebrew::EnvConfig)) }
  subject(:env_config) { described_class }

  describe "ENVS" do
    it "sorts alphabetically" do
      expect(Homebrew::EnvConfig::ENVS.keys).to eql(Homebrew::EnvConfig::ENVS.keys.sort)
    end

    it "hides the system environment priority setting" do
      expect(env_config.hidden?(Homebrew::EnvConfig::ENVS.fetch(:HOMEBREW_SYSTEM_ENV_TAKES_PRIORITY))).to be(true)
    end
  end

  describe ".env_method_name" do
    it "generates method names" do
      expect(env_config.env_method_name(:HOMEBREW_FOO, {})).to eql("foo")
    end

    it "generates boolean method names" do
      expect(env_config.env_method_name(:HOMEBREW_BAR, { boolean: true })).to eql("bar?")
    end
  end

  describe ".env_value" do
    it "deprecates variables using ENVS metadata" do
      ENV["HOMEBREW_TEST_DEPRECATED"] = "1"

      expect { env_config.env_value(:HOMEBREW_TEST_DEPRECATED, odeprecated: true) }
        .to raise_error(MethodDeprecatedError, /HOMEBREW_TEST_DEPRECATED.*deprecated/)
    ensure
      ENV["HOMEBREW_TEST_DEPRECATED"] = nil
    end

    it "disables variables using ENVS metadata" do
      ENV["HOMEBREW_TEST_DISABLED"] = "1"

      expect { env_config.env_value(:HOMEBREW_TEST_DISABLED, odisabled: true) }
        .to raise_error(MethodDeprecatedError, /HOMEBREW_TEST_DISABLED.*disabled/)
    ensure
      ENV["HOMEBREW_TEST_DISABLED"] = nil
    end

    it "applies variable deprecations to matching commands" do
      with_env(HOMEBREW_TEST_DEPRECATED: "1", HOMEBREW_COMMAND: "install") do
        expect { env_config.env_value(:HOMEBREW_TEST_DEPRECATED, odeprecated: true, commands: ["install"]) }
          .to raise_error(MethodDeprecatedError, /HOMEBREW_TEST_DEPRECATED.*deprecated/)
      end
    end

    it "skips variable deprecations for other commands" do
      with_env(HOMEBREW_TEST_DEPRECATED: "1", HOMEBREW_COMMAND: "info") do
        expect(env_config.env_value(:HOMEBREW_TEST_DEPRECATED, odeprecated: true, commands: ["install"]))
          .to eq("1")
      end
    end

    it "applies variable deprecations to matching subcommands" do
      with_env(HOMEBREW_TEST_DEPRECATED: "1", HOMEBREW_SUBCOMMAND: "install") do
        expect { env_config.env_value(:HOMEBREW_TEST_DEPRECATED, odeprecated: true, subcommands: ["install"]) }
          .to raise_error(MethodDeprecatedError, /HOMEBREW_TEST_DEPRECATED.*deprecated/)
      end
    end

    it "skips variable deprecations for other subcommands" do
      with_env(HOMEBREW_TEST_DEPRECATED: "1", HOMEBREW_SUBCOMMAND: "dump") do
        expect(env_config.env_value(:HOMEBREW_TEST_DEPRECATED, odeprecated: true, subcommands: ["install"]))
          .to eq("1")
      end
    end

    it "copies a variable's value to its unset replacement variable" do
      ENV["HOMEBREW_TEST_REPLACED"] = "value"

      env_config.env_value(:HOMEBREW_TEST_REPLACED, replacement: :HOMEBREW_TEST_REPLACEMENT)

      expect(ENV.fetch("HOMEBREW_TEST_REPLACEMENT")).to eq("value")
    end

    it "keeps the value of a replacement variable that is already set" do
      ENV["HOMEBREW_TEST_REPLACED"] = "value"
      ENV["HOMEBREW_TEST_REPLACEMENT"] = "existing value"

      env_config.env_value(:HOMEBREW_TEST_REPLACED, replacement: :HOMEBREW_TEST_REPLACEMENT)

      expect(ENV.fetch("HOMEBREW_TEST_REPLACEMENT")).to eq("existing value")
    end
  end

  describe ".auto_update_secs" do
    before do
      %w[HOMEBREW_AUTO_UPDATE_SECS HOMEBREW_AUTO_UPDATE_TAP HOMEBREW_DEV_CMD_RUN HOMEBREW_NO_INSTALL_FROM_API]
        .each { |variable| ENV.delete(variable) }
    end

    it "defaults to a day" do
      expect(env_config.auto_update_secs).to eq("86400")
    end

    it "defaults to an hour once a developer command has been run" do
      ENV["HOMEBREW_DEV_CMD_RUN"] = "1"

      expect(env_config.auto_update_secs).to eq("3600")
    end
  end

  describe ".check_deprecated_bash_variables" do
    before do
      ENV.delete("HOMEBREW_FORCE_BREW_WRAPPER")
      ENV.delete("HOMEBREW_FORCE_BREW_WRAPPER_HELP_MESSAGE")
      ENV.delete("HOMEBREW_NO_FORCE_BREW_WRAPPER")
    end

    test_each(%w[
      HOMEBREW_FORCE_BREW_WRAPPER
      HOMEBREW_FORCE_BREW_WRAPPER_HELP_MESSAGE
      HOMEBREW_NO_FORCE_BREW_WRAPPER
    ]) do |variable|
      it "deprecates the obsolete Bash setting #{variable}" do
        ENV[variable] = "1"

        expect { env_config.check_deprecated_bash_variables }
          .to raise_error(MethodDeprecatedError, /#{variable}.*deprecated/)
      end
    end

    it "leaves Ruby settings to their accessors" do
      ENV["HOMEBREW_BAT_THEME"] = "GitHub"
      ENV["HOMEBREW_PRY"] = "1"
      ENV["HOMEBREW_REQUIRE_TAP_TRUST"] = "1"

      expect { env_config.check_deprecated_bash_variables }.not_to raise_error
    end

    it "ignores blank values" do
      ENV["HOMEBREW_FORCE_BREW_WRAPPER"] = ""

      expect { env_config.check_deprecated_bash_variables }.not_to raise_error
    end

    context "with deprecated wrapper settings outside developer mode" do
      before do
        ENV["HOMEBREW_FORCE_BREW_WRAPPER"] = "/wrapper/brew"
        ENV["HOMEBREW_NO_FORCE_BREW_WRAPPER"] = "0"
        ENV.delete("HOMEBREW_TESTS")
        ENV.delete("HOMEBREW_DEVELOPER")
        ENV.delete("GITHUB_ACTIONS")

        Homebrew.raise_deprecation_exceptions = false
        allow(Homebrew).to receive(:auditing?).and_return(false)
        stub_const("Homebrew::EnvConfig::WARNED_DEPRECATED_ENVS", Set.new)
      end

      let(:warnings) do
        "Warning: Calling HOMEBREW_FORCE_BREW_WRAPPER is deprecated. Use your wrapper directly instead.\n" \
          "Warning: Calling HOMEBREW_NO_FORCE_BREW_WRAPPER is deprecated. " \
          "Use an environment without $HOMEBREW_NO_FORCE_BREW_WRAPPER instead.\n"
      end

      it "warns once per variable even when checked or read again" do
        expect do
          2.times { env_config.check_deprecated_bash_variables }
          env_config.force_brew_wrapper
          env_config.no_force_brew_wrapper?
        end.to output(warnings).to_stderr
      end
    end
  end

  describe ".allowed_taps" do
    it "deprecates the tap allowlist" do
      ENV["HOMEBREW_ALLOWED_TAPS"] = "user/repo"

      expect { env_config.allowed_taps }
        .to raise_error(MethodDeprecatedError, /HOMEBREW_ALLOWED_TAPS.*deprecated/)
    end
  end

  describe ".forbidden_cask_artifacts" do
    it "deprecates the artifact denylist" do
      ENV["HOMEBREW_FORBIDDEN_CASK_ARTIFACTS"] = "pkg installer"

      expect { env_config.forbidden_cask_artifacts }
        .to raise_error(MethodDeprecatedError, /HOMEBREW_FORBIDDEN_CASK_ARTIFACTS.*deprecated/)
    end
  end

  describe ".forbid_casks?" do
    it "deprecates refusing all casks" do
      ENV["HOMEBREW_FORBID_CASKS"] = "1"

      expect { env_config.forbid_casks? }
        .to raise_error(MethodDeprecatedError, /HOMEBREW_FORBID_CASKS.*deprecated/)
    end
  end

  describe ".force_brew_wrapper" do
    it "deprecates requiring a wrapper" do
      ENV["HOMEBREW_FORCE_BREW_WRAPPER"] = "/wrapper/brew"

      expect { env_config.force_brew_wrapper }
        .to raise_error(MethodDeprecatedError, /HOMEBREW_FORCE_BREW_WRAPPER.*deprecated/)
    end
  end

  describe ".force_brew_wrapper_help_message" do
    it "deprecates custom wrapper help" do
      ENV["HOMEBREW_FORCE_BREW_WRAPPER_HELP_MESSAGE"] = "Contact support."

      expect { env_config.force_brew_wrapper_help_message }
        .to raise_error(MethodDeprecatedError, /HOMEBREW_FORCE_BREW_WRAPPER_HELP_MESSAGE.*deprecated/)
    end
  end

  describe ".no_force_brew_wrapper?" do
    it "deprecates the wrapper opt-out" do
      ENV["HOMEBREW_NO_FORCE_BREW_WRAPPER"] = "1"

      expect { env_config.no_force_brew_wrapper? }
        .to raise_error(MethodDeprecatedError, /HOMEBREW_NO_FORCE_BREW_WRAPPER.*deprecated/)
    end
  end

  describe ".arch" do
    it "deprecates overriding the compiler architecture" do
      ENV["HOMEBREW_ARCH"] = "haswell"

      expect { env_config.arch }
        .to raise_error(MethodDeprecatedError, /HOMEBREW_ARCH.*deprecated.*default/)
    end

    it "preserves the default native architecture" do
      ENV.delete("HOMEBREW_ARCH")

      expect(env_config.arch).to eq("native")
    end

    it "preserves an explicit architecture during deprecation" do
      ENV["HOMEBREW_ARCH"] = "haswell"
      allow(env_config).to receive(:odeprecated)

      expect(env_config.arch).to eq("haswell")
    end
  end

  describe ".non_default_variable?" do
    it "detects whether a variable has a non-default value" do
      ENV["HOMEBREW_CURL_RETRIES"] = "4"
      ENV["HOMEBREW_BAT"] = "false"

      expect([
        env_config.non_default_variable?(:HOMEBREW_CURL_RETRIES),
        env_config.non_default_variable?(:HOMEBREW_BAT),
      ]).to eq([true, false])
    end

    it "compares values with callable defaults" do
      ENV["HOMEBREW_MAKE_JOBS"] = "8"
      allow(Hardware::CPU).to receive(:cores).and_return(8)

      expect(env_config.non_default_variable?(:HOMEBREW_MAKE_JOBS)).to be(false)
    end

    it "treats blank boolean values as default like their accessors" do
      ENV["HOMEBREW_SBOM"] = ""

      expect(env_config.non_default_variable?(:HOMEBREW_SBOM)).to be(false)
    end

    it "treats values matching computed defaults as default" do
      ENV["HOMEBREW_PIP_INDEX_URL"] = "https://pypi.org/simple"
      ENV["HOMEBREW_SSH_CONFIG_PATH"] = "#{Dir.home}/.ssh/config"
      ENV["HOMEBREW_AUTO_UPDATE_SECS"] = "300"
      ENV["HOMEBREW_NO_INSTALL_FROM_API"] = "1"
      ENV.delete("HOMEBREW_AUTO_UPDATE_TAP")
      ENV.delete("HOMEBREW_DEV_CMD_RUN")

      expect([
        env_config.non_default_variable?(:HOMEBREW_PIP_INDEX_URL),
        env_config.non_default_variable?(:HOMEBREW_SSH_CONFIG_PATH),
        env_config.non_default_variable?(:HOMEBREW_AUTO_UPDATE_SECS),
      ]).to eq([false, false, false])
    end

    it "compares boolean defaults computed at runtime" do
      ENV["HOMEBREW_FORBID_PACKAGES_FROM_PATHS"] = "1"
      ENV.delete("HOMEBREW_TESTS")
      ENV.delete("HOMEBREW_DEVELOPER")

      expect(env_config.non_default_variable?(:HOMEBREW_FORBID_PACKAGES_FROM_PATHS)).to be(false)
    end
  end

  describe ".user_set_variable?" do
    it "only counts HOMEBREW_* variables recorded by bin/brew as user-set" do
      ENV["HOMEBREW_USER_SET_VARS"] = "HOMEBREW_CURL_RETRIES HOMEBREW_BAT"
      ENV["HOMEBREW_CURL_RETRIES"] = "4"
      ENV["HOMEBREW_EDITOR"] = "vim"
      ENV["SUDO_ASKPASS"] = "/usr/bin/ssh-askpass"
      ENV.delete("HOMEBREW_BAT")

      expect([
        env_config.user_set_variable?(:HOMEBREW_CURL_RETRIES),
        env_config.user_set_variable?(:HOMEBREW_EDITOR),
        env_config.user_set_variable?(:SUDO_ASKPASS),
        env_config.user_set_variable?(:HOMEBREW_BAT),
      ]).to eq([true, false, true, false])
    end
  end

  describe ".default_description" do
    it "prefers human default text over literal defaults" do
      expect([
        env_config.default_description(:HOMEBREW_MAKE_JOBS),
        env_config.default_description(:HOMEBREW_API_AUTO_UPDATE_SECS),
        env_config.default_description(:HOMEBREW_BAT),
        env_config.default_description(:HOMEBREW_REMOVED_VARIABLE),
      ]).to eq(["The number of available CPU cores.", "`450`.", nil, nil])
    end
  end

  describe "ANALYTICS_VARIABLES" do
    it "excludes variables that prevent analytics" do
      expect(Homebrew::EnvConfig::ANALYTICS_VARIABLES).to eq(
        Homebrew::EnvConfig::ENVS.keys - [:HOMEBREW_NO_ANALYTICS],
      )
    end
  end

  describe ".non_default_variables" do
    before do
      Homebrew::EnvConfig::ENVS.each_key { |env| ENV.delete(env.to_s) }
      ENV["HOMEBREW_USER_SET_VARS"] = "HOMEBREW_CURL_RETRIES HOMEBREW_GITHUB_API_TOKEN " \
                                      "HOMEBREW_NO_AUTO_UPDATE HOMEBREW_BAT HOMEBREW_REQUIRE_TAP_TRUST"
      ENV["HOMEBREW_CURL_RETRIES"] = "4"
      ENV["HOMEBREW_GITHUB_API_TOKEN"] = "secret"
      ENV["HOMEBREW_NO_AUTO_UPDATE"] = "1"
      ENV["HOMEBREW_BAT"] = "false"
      ENV["HOMEBREW_REQUIRE_TAP_TRUST"] = "1"
      ENV["HOMEBREW_EDITOR"] = "vim"
    end

    it "returns names of user-set variables with non-default values" do
      expect(env_config.non_default_variables)
        .to eq(%w[HOMEBREW_CURL_RETRIES HOMEBREW_GITHUB_API_TOKEN HOMEBREW_NO_AUTO_UPDATE])
    end
  end

  describe ".artifact_domain" do
    it "returns value if set" do
      ENV["HOMEBREW_ARTIFACT_DOMAIN"] = "https://brew.sh"
      expect(env_config.artifact_domain).to eql("https://brew.sh")
    end

    it "returns nil if empty" do
      ENV["HOMEBREW_ARTIFACT_DOMAIN"] = ""
      expect(env_config.artifact_domain).to be_nil
    end
  end

  describe ".bottle_domain_custom?" do
    it "returns true for a custom bottle domain" do
      ENV["HOMEBREW_BOTTLE_DOMAIN"] = "https://mirror.example.com"

      expect(env_config.bottle_domain_custom?).to be(true)
    end

    it "returns false for the default bottle domain" do
      ENV["HOMEBREW_BOTTLE_DOMAIN"] = HOMEBREW_BOTTLE_DEFAULT_DOMAIN

      expect(env_config.bottle_domain_custom?).to be(false)
    end
  end

  describe ".cleanup_periodic_full_days" do
    it "returns value if set" do
      ENV["HOMEBREW_CLEANUP_PERIODIC_FULL_DAYS"] = "360"
      expect(env_config.cleanup_periodic_full_days).to eql("360")
    end

    it "returns default if unset" do
      ENV["HOMEBREW_CLEANUP_PERIODIC_FULL_DAYS"] = nil
      expect(env_config.cleanup_periodic_full_days).to eql("30")
    end
  end

  describe ".bat?" do
    it "returns true if set" do
      ENV["HOMEBREW_BAT"] = "1"
      expect(env_config.bat?).to be(true)
    end

    it "returns false if unset" do
      ENV["HOMEBREW_BAT"] = nil
      expect(env_config.bat?).to be(false)
    end

    it "returns false if set to a falsey value" do
      ENV["HOMEBREW_BAT"] = "0"
      expect(env_config.bat?).to be(false)
    end
  end

  describe ".ask?" do
    before do
      ENV["HOMEBREW_ASK"] = nil
      ENV["HOMEBREW_NO_ASK"] = nil
    end

    it "returns true by default" do
      expect(env_config.ask?).to be(true)
    end

    it "returns false if HOMEBREW_NO_ASK is set" do
      ENV["HOMEBREW_NO_ASK"] = "1"
      expect(env_config.ask?).to be(false)
    end

    it "disables HOMEBREW_ASK" do
      ENV["HOMEBREW_ASK"] = "1"
      expect { env_config.ask? }.to raise_error(MethodDeprecatedError, /HOMEBREW_ASK.*disabled/)
    end
  end

  describe ".color?" do
    before do
      ENV["HOMEBREW_COLOR"] = nil
      ENV["HOMEBREW_NO_COLOR"] = nil
    end

    it "returns false if HOMEBREW_NO_COLOR is set" do
      ENV["HOMEBREW_COLOR"] = "1"
      ENV["HOMEBREW_NO_COLOR"] = "1"
      expect(env_config.color?).to be(false)
    end
  end

  describe ".make_jobs" do
    it "returns value if positive" do
      ENV["HOMEBREW_MAKE_JOBS"] = "4"
      expect(env_config.make_jobs).to eql("4")
    end

    it "returns default if negative", :aggregate_failures do
      ENV["HOMEBREW_MAKE_JOBS"] = "-1"
      expect(Hardware::CPU).to receive(:cores).and_return(16)
      expect(env_config.make_jobs).to eql("16")
    end
  end

  describe ".cask_opts" do
    it "dies naming the variable on an unbalanced quote" do
      ENV["HOMEBREW_CASK_OPTS"] = '--appdir="/Applications'

      expect { env_config.cask_opts }
        .to raise_error(SystemExit)
        .and output(/HOMEBREW_CASK_OPTS is not valid shell syntax/).to_stderr
    end
  end

  describe ".cask_opts_binaries?" do
    it "follows the last binaries option in HOMEBREW_CASK_OPTS", :aggregate_failures do
      ENV["HOMEBREW_CASK_OPTS"] = "--no-binaries --appdir=/Applications --binaries"
      expect(env_config.cask_opts_binaries?).to be(true)

      ENV["HOMEBREW_CASK_OPTS"] = "--binaries --appdir=/Applications --no-binaries"
      expect(env_config.cask_opts_binaries?).to be(false)
    end
  end

  describe ".bundle_describe?" do
    it "returns true if unset" do
      with_env(HOMEBREW_BUNDLE_DESCRIBE: nil, HOMEBREW_BUNDLE_NO_DESCRIBE: nil) do
        expect(env_config.bundle_describe?).to be(true)
      end
    end

    it "returns false if HOMEBREW_BUNDLE_NO_DESCRIBE is set" do
      with_env(HOMEBREW_BUNDLE_DESCRIBE: "1", HOMEBREW_BUNDLE_NO_DESCRIBE: "1") do
        expect(env_config.bundle_describe?).to be(false)
      end
    end

    it "disables HOMEBREW_BUNDLE_DESCRIBE" do
      with_env(HOMEBREW_BUNDLE_DESCRIBE: "1") do
        expect { env_config.bundle_describe? }
          .to raise_error(MethodDeprecatedError, /HOMEBREW_BUNDLE_DESCRIBE.*disabled/)
      end
    end
  end

  describe ".bundle_no_secrets?" do
    it "returns true if unset" do
      with_env(HOMEBREW_BUNDLE_NO_SECRETS: nil, HOMEBREW_BUNDLE_SECRETS: nil) do
        expect(env_config.bundle_no_secrets?).to be(true)
      end
    end

    it "returns false if HOMEBREW_BUNDLE_SECRETS is set" do
      with_env(HOMEBREW_BUNDLE_NO_SECRETS: "1", HOMEBREW_BUNDLE_SECRETS: "1") do
        expect(env_config.bundle_no_secrets?).to be(false)
      end
    end

    it "disables HOMEBREW_BUNDLE_NO_SECRETS" do
      with_env(HOMEBREW_BUNDLE_NO_SECRETS: "1", HOMEBREW_BUNDLE_SECRETS: nil) do
        expect { env_config.bundle_no_secrets? }
          .to raise_error(MethodDeprecatedError, /HOMEBREW_BUNDLE_NO_SECRETS.*disabled/)
      end
    end
  end

  describe ".use_internal_api?" do
    it "disables HOMEBREW_USE_INTERNAL_API" do
      with_env(HOMEBREW_USE_INTERNAL_API: "1") do
        expect { env_config.use_internal_api? }
          .to raise_error(MethodDeprecatedError, /HOMEBREW_USE_INTERNAL_API.*disabled/)
      end
    end
  end

  describe ".forbid_packages_from_paths?" do
    around do |example|
      with_env(HOMEBREW_TESTS: ENV.fetch("HOMEBREW_TESTS", nil)) { example.run }
    end

    before do
      ENV["HOMEBREW_FORBID_PACKAGES_FROM_PATHS"] = nil
      ENV["HOMEBREW_DEVELOPER"] = nil
      ENV["HOMEBREW_TESTS"] = nil
    end

    it "returns true if HOMEBREW_FORBID_PACKAGES_FROM_PATHS is set" do
      ENV["HOMEBREW_FORBID_PACKAGES_FROM_PATHS"] = "1"
      expect(env_config.forbid_packages_from_paths?).to be(true)
    end

    it "returns true if HOMEBREW_DEVELOPER is not set" do
      ENV["HOMEBREW_DEVELOPER"] = nil
      expect(env_config.forbid_packages_from_paths?).to be(true)
    end

    it "returns true for developers without HOMEBREW_FORBID_PACKAGES_FROM_PATHS" do
      ENV["HOMEBREW_DEVELOPER"] = "1"
      ENV["HOMEBREW_FORBID_PACKAGES_FROM_PATHS"] = nil
      expect(env_config.forbid_packages_from_paths?).to be(true)
    end

    it "returns true if both HOMEBREW_DEVELOPER and HOMEBREW_FORBID_PACKAGES_FROM_PATHS are set" do
      ENV["HOMEBREW_DEVELOPER"] = "1"
      ENV["HOMEBREW_FORBID_PACKAGES_FROM_PATHS"] = "1"
      expect(env_config.forbid_packages_from_paths?).to be(true)
    end
  end

  describe ".upgrade_auto_updates_casks?" do
    around do |example|
      with_env(
        HOMEBREW_DEVELOPER:                     nil,
        HOMEBREW_UPGRADE_AUTO_UPDATES_CASKS:    nil,
        HOMEBREW_NO_UPGRADE_AUTO_UPDATES_CASKS: nil,
      ) { example.run }
    end

    it "returns true by default" do
      ENV["HOMEBREW_DEVELOPER"] = "1"
      expect(env_config.upgrade_auto_updates_casks?).to be(true)
    end

    it "returns true if set to a falsey value" do
      ENV["HOMEBREW_UPGRADE_AUTO_UPDATES_CASKS"] = "0"
      expect(env_config.upgrade_auto_updates_casks?).to be(true)
    end

    it "returns false if HOMEBREW_NO_UPGRADE_AUTO_UPDATES_CASKS is set" do
      ENV["HOMEBREW_UPGRADE_AUTO_UPDATES_CASKS"] = "1"
      ENV["HOMEBREW_NO_UPGRADE_AUTO_UPDATES_CASKS"] = "1"
      expect(env_config.upgrade_auto_updates_casks?).to be(false)
    end
  end

  describe ".sandbox_linux?" do
    around do |example|
      with_env(
        HOMEBREW_DEVELOPER:        nil,
        HOMEBREW_NO_SANDBOX_LINUX: nil,
        HOMEBREW_SANDBOX_LINUX:    nil,
      ) { example.run }
    end

    it "returns true by default" do
      expect(env_config.sandbox_linux?).to be(true)
    end

    it "returns true for developers" do
      ENV["HOMEBREW_DEVELOPER"] = "1"
      expect(env_config.sandbox_linux?).to be(true)
    end

    it "disables HOMEBREW_SANDBOX_LINUX" do
      ENV["HOMEBREW_SANDBOX_LINUX"] = "1"
      expect { env_config.sandbox_linux? }.to raise_error(MethodDeprecatedError, /HOMEBREW_SANDBOX_LINUX.*disabled/)
    end

    it "deprecates HOMEBREW_NO_SANDBOX_LINUX" do
      ENV["HOMEBREW_NO_SANDBOX_LINUX"] = "1"
      expect { env_config.sandbox_linux? }
        .to raise_error(MethodDeprecatedError, /HOMEBREW_NO_SANDBOX_LINUX.*deprecated.*Landlock-enabled Linux kernel/)
    end
  end

  describe ".sbom?" do
    around do |example|
      with_env(HOMEBREW_SBOM: nil) { example.run }
    end

    it "returns true by default" do
      expect(env_config.sbom?).to be(true)
    end

    it "returns true if set to a falsey value" do
      ENV["HOMEBREW_SBOM"] = "0"
      expect(env_config.sbom?).to be(true)
    end

    it "is hidden" do
      expect(env_config.hidden?(Homebrew::EnvConfig::ENVS.fetch(:HOMEBREW_SBOM))).to be(true)
    end
  end

  describe ".no_sandbox_cask?" do
    it "disables HOMEBREW_NO_SANDBOX_CASK" do
      ENV["HOMEBREW_NO_SANDBOX_CASK"] = "1"
      expect { env_config.no_sandbox_cask? }
        .to raise_error(MethodDeprecatedError, /HOMEBREW_NO_SANDBOX_CASK.*disabled/)
    ensure
      ENV["HOMEBREW_NO_SANDBOX_CASK"] = nil
    end
  end

  describe ".require_tap_trust?" do
    around do |example|
      with_env(
        HOMEBREW_REQUIRE_TAP_TRUST:    nil,
        HOMEBREW_NO_REQUIRE_TAP_TRUST: nil,
      ) { example.run }
    end

    it "returns true by default" do
      expect(env_config.require_tap_trust?).to be(true)
    end

    it "deprecates HOMEBREW_REQUIRE_TAP_TRUST" do
      ENV["HOMEBREW_REQUIRE_TAP_TRUST"] = "1"
      expect { env_config.require_tap_trust? }
        .to raise_error(MethodDeprecatedError, /HOMEBREW_REQUIRE_TAP_TRUST.*deprecated.*default behaviour/)
    end

    it "deprecates HOMEBREW_NO_REQUIRE_TAP_TRUST" do
      ENV["HOMEBREW_NO_REQUIRE_TAP_TRUST"] = "1"
      expect { env_config.require_tap_trust? }
        .to raise_error(MethodDeprecatedError, /HOMEBREW_NO_REQUIRE_TAP_TRUST.*deprecated.*`brew trust`/)
    end
  end

  describe ".bundle_install_cleanup?" do
    it "deprecates HOMEBREW_BUNDLE_INSTALL_CLEANUP" do
      ENV["HOMEBREW_BUNDLE_INSTALL_CLEANUP"] = "1"
      expect { env_config.bundle_install_cleanup? }
        .to raise_error(MethodDeprecatedError, /HOMEBREW_BUNDLE_INSTALL_CLEANUP.*deprecated.*`brew bundle cleanup`/)
    ensure
      ENV["HOMEBREW_BUNDLE_INSTALL_CLEANUP"] = nil
    end
  end

  describe ".bundle_force_install_cleanup?" do
    it "deprecates HOMEBREW_BUNDLE_FORCE_INSTALL_CLEANUP" do
      ENV["HOMEBREW_BUNDLE_FORCE_INSTALL_CLEANUP"] = "1"
      expect { env_config.bundle_force_install_cleanup? }
        .to raise_error(MethodDeprecatedError, /HOMEBREW_BUNDLE_FORCE_INSTALL_CLEANUP.*deprecated.*cleanup --force/)
    ensure
      ENV["HOMEBREW_BUNDLE_FORCE_INSTALL_CLEANUP"] = nil
    end
  end

  describe ".eval_all?" do
    it "disables HOMEBREW_EVAL_ALL" do
      ENV["HOMEBREW_EVAL_ALL"] = "1"
      expect { env_config.eval_all? }
        .to raise_error(MethodDeprecatedError, /HOMEBREW_EVAL_ALL.*disabled.*default trusted-tap behaviour/)
    ensure
      ENV["HOMEBREW_EVAL_ALL"] = nil
    end
  end

  describe ".no_eval_env_scrubbing?" do
    it "disables HOMEBREW_NO_EVAL_ENV_SCRUBBING" do
      ENV["HOMEBREW_NO_EVAL_ENV_SCRUBBING"] = "1"
      expect { env_config.no_eval_env_scrubbing? }
        .to raise_error(MethodDeprecatedError, /HOMEBREW_NO_EVAL_ENV_SCRUBBING.*disabled/)
    ensure
      ENV["HOMEBREW_NO_EVAL_ENV_SCRUBBING"] = nil
    end
  end
end
