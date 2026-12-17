# typed: strict
# frozen_string_literal: true

module OS
  module Linux
    module Diagnostic
      module Checks
        sig { returns(T.nilable(::Homebrew::Diagnostic::Finding)) }
        def check_supported_architecture
          return if ::Hardware::CPU.intel?
          return if ::Hardware::CPU.arm64?

          ::Homebrew::Diagnostic::Finding.new(
            <<~EOS,
              Your CPU architecture (#{::Hardware::CPU.arch}) is not supported. We only support
              x86_64 or ARM64/AArch64 CPU architectures. You will be unable to use binary packages (bottles).
            EOS
            tier: 2,
          )
        end

        sig { returns(T.nilable(::Homebrew::Diagnostic::Finding)) }
        def check_glibc_minimum_version
          return unless OS::Linux::Glibc.below_minimum_version?

          ::Homebrew::Diagnostic::Finding.new(
            <<~EOS,
              Your system glibc #{OS::Linux::Glibc.system_version} is too old.
              We only support glibc #{OS::Linux::Glibc.minimum_version} or later.
            EOS
            tier:        :unsupported,
            remediation: <<~EOS,
              We recommend updating to a newer version via your distribution's
              package manager, upgrading your distribution to the latest version,
              or changing distributions.
            EOS
          )
        end

        sig { returns(T.nilable(::Homebrew::Diagnostic::Finding)) }
        def check_glibc_version
          return unless OS::Linux::Glibc.below_ci_version?

          # We want to bypass this check in some tests.
          return if ENV["HOMEBREW_GLIBC_TESTING"]

          ::Homebrew::Diagnostic::Finding.new(
            <<~EOS,
              Your system glibc #{OS::Linux::Glibc.system_version} is too old.
              We will need to automatically install a newer version.
            EOS
            tier:        2,
            remediation: <<~EOS,
              We recommend updating to a newer version via your distribution's
              package manager, upgrading your distribution to the latest version,
              or changing distributions.
            EOS
          )
        end

        sig { returns(T.nilable(::Homebrew::Diagnostic::Finding)) }
        def check_glibc_next_version
          return if OS::LINUX_GLIBC_NEXT_CI_VERSION.blank?
          return if OS::Linux::Glibc.below_ci_version?
          return if OS::Linux::Glibc.system_version >= OS::LINUX_GLIBC_NEXT_CI_VERSION

          # We want to bypass this check in some tests.
          return if ENV["HOMEBREW_GLIBC_TESTING"] || ENV["CI"] || ENV["HOMEBREW_TEST_BOT"].present?

          ::Homebrew::Diagnostic::Finding.new(
            <<~EOS,
              Your system glibc #{OS::Linux::Glibc.system_version} is older than #{OS::LINUX_GLIBC_NEXT_CI_VERSION}.
              An upcoming brew release will automatically install a newer version.
            EOS
            remediation: <<~EOS,
              We recommend updating to a newer version via your distribution's
              package manager, upgrading your distribution to the latest version,
              or changing distributions.
            EOS
          )
        end

        sig { returns(T.nilable(::Homebrew::Diagnostic::Finding)) }
        def check_kernel_minimum_version
          return unless OS::Linux::Kernel.below_minimum_version?

          ::Homebrew::Diagnostic::Finding.new(
            <<~EOS,
              Your Linux kernel #{OS.kernel_version} is too old.
              We only support kernel #{OS::Linux::Kernel.minimum_version} or later.
              You will be unable to use binary packages (bottles).
            EOS
            tier:        3,
            remediation: <<~EOS,
              We recommend updating to a newer version via your distribution's
              package manager, upgrading your distribution to the latest version,
              or changing distributions.
            EOS
          )
        end

        sig { returns(T.nilable(::Homebrew::Diagnostic::Finding)) }
        def check_linux_sandbox
          return unless Homebrew::EnvConfig.sandbox_linux?

          return if OS::Linux.inside_docker? && !GitHub::Actions.env_set?

          state = ::Sandbox.state
          return if state == :available

          ::Homebrew::Diagnostic::Finding.new(
            ::Sandbox.failure_reason || "The Linux sandbox is not available.",
            remediation: (
              if state == :missing_fiddle
                "Run Homebrew with its vendored Ruby, which includes Fiddle."
              else
                <<~EOS.chomp
                  Homebrew's Linux sandbox requires a kernel with Landlock enabled.
                  Upgrade to a Linux kernel with Landlock enabled.
                EOS
              end
            ),
          )
        end
      end
    end
  end
end
