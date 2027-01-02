# typed: strict
# frozen_string_literal: true

require "test_bot/shorter_prefix"

module Homebrew
  module TestBot
    class Setup < Test
      sig { params(args: Homebrew::Cmd::TestBotCmd::Args).returns(Step) }
      def run!(args:)
        test_header(:Setup)

        test "brew", "install-bundler-gems", "--add-groups=ast,audit,bottle,formula_test,livecheck,style"

        # Always output `brew config` output even when it doesn't fail.
        test "brew", "config", verbose: true

        setup_shorter_prefix if !@dry_run && !ShorterPrefix.available? && verify_shorter_prefix?(args)

        ignore_doctor_failure = ENV["HOMEBREW_TEST_BOT_IGNORE_DOCTOR_FAILURE"].present?
        if ENV["HOMEBREW_TEST_BOT_VERBOSE_DOCTOR"]
          test "brew", "doctor", "--debug", verbose: true, ignore_failures: ignore_doctor_failure
        else
          test "brew", "doctor", ignore_failures: ignore_doctor_failure
        end
      end

      private

      sig { void }
      def setup_shorter_prefix
        parent = ShorterPrefix::PARENT
        if parent.exist? || parent.symlink?
          opoo "Cannot use #{parent} as a writable directory. Skipping shorter-prefix checks."
          return
        end

        parent.mkdir(0700)
      rescue SystemCallError => e
        permission_denied = e.is_a?(Errno::EACCES) || e.is_a?(Errno::EPERM)
        return if permission_denied && create_shorter_prefix_with_sudo

        opoo "Could not create #{parent}. Skipping shorter-prefix checks.\n#{e.message}"
      end

      sig { returns(T::Boolean) }
      def create_shorter_prefix_with_sudo
        return false unless GitHub::Actions.env_set?
        return false if ENV["GITHUB_ACTIONS_HOMEBREW_SELF_HOSTED"].present?
        return false if ENV["RUNNER_ENVIRONMENT"] == "self-hosted"
        return false unless SystemCommand.sudo_available?

        SystemCommand.quiet_system(
          "sudo", "-n", "/usr/bin/install", "-d", "-m", "700", "-o", Process.uid.to_s, ShorterPrefix::PARENT
        )
      end
    end
  end
end
