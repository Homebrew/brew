# typed: strict
# frozen_string_literal: true

require "extend/os/mac/pkgconf"
require "extend/os/mac/diagnostic/cask"
require "extend/os/mac/diagnostic/filesystem"
require "extend/os/mac/diagnostic/libraries"
require "extend/os/mac/diagnostic/xcode"

module OS
  module Mac
    module Diagnostic
      class Volumes
        sig { void }
        def initialize
          @volumes = T.let(get_mounts, T::Array[String])
        end

        sig { params(path: T.nilable(::Pathname)).returns(Integer) }
        def index_of(path)
          vols = get_mounts path

          # no volume found
          return -1 if vols.empty?

          vol_index = @volumes.index(vols[0])
          # volume not found in volume list
          return -1 if vol_index.nil?

          vol_index
        end

        sig { params(path: T.nilable(::Pathname)).returns(T::Array[String]) }
        def get_mounts(path = nil)
          vols = []
          # get the volume of path, if path is nil returns all volumes

          args = %w[/bin/df -P]
          args << path.to_s if path

          Utils.popen_read(*args) do |io|
            io.each_line do |line|
              case line.chomp
                # regex matches: /dev/disk0s2   489562928 440803616  48247312    91%    /
              when /^.+\s+[0-9]+\s+[0-9]+\s+[0-9]+\s+[0-9]{1,3}%\s+(.+)/
                vols << Regexp.last_match(1)
              end
            end
          end
          vols
        end
      end

      module Checks
        extend T::Helpers

        requires_ancestor { Homebrew::Diagnostic::Checks }

        sig { params(verbose: T::Boolean).void }
        def initialize(verbose: true)
          super
          @found = T.let([], T::Array[String])
        end

        sig { returns(T::Array[String]) }
        def fatal_preinstall_checks
          checks = %w[
            check_access_directories
            check_homebrew_prefix_in_sandbox
          ]

          # We need the developer tools for `codesign` on Intel:
          # https://github.com/Homebrew/brew/issues/23418
          checks << "check_for_installed_developer_tools" unless ::Hardware::CPU.arm?

          checks.freeze
        end

        sig { returns(T::Array[String]) }
        def fatal_build_from_source_checks
          %w[
            check_for_installed_developer_tools
            check_xcode_license_approved
            check_xcode_minimum_version
            check_clt_minimum_version
            check_if_xcode_needs_clt_installed
            check_if_supported_sdk_available
          ].freeze
        end

        sig { returns(T::Array[String]) }
        def fatal_setup_build_environment_checks
          %w[
            check_xcode_minimum_version
            check_clt_minimum_version
            check_if_supported_sdk_available
          ].freeze
        end

        sig { returns(T::Array[String]) }
        def supported_configuration_checks
          (super + %w[
            check_for_unsupported_macos
          ]).freeze
        end

        sig { returns(T::Array[String]) }
        def build_from_source_checks
          %w[
            check_for_installed_developer_tools
            check_xcode_up_to_date
            check_clt_up_to_date
          ].freeze
        end

        sig { returns(T.nilable(::Homebrew::Diagnostic::Finding)) }
        def check_for_unsupported_macos
          return if Homebrew::EnvConfig.developer?
          return if ENV["HOMEBREW_INTEGRATION_TEST"]

          tier = 2
          version = MacOS.version
          message = if OS::Mac.version.outdated_release?
            tier = 3
            "Homebrew and Apple no longer support this version."
          elsif ::Hardware::CPU.intel?
            tier = 3
            version = "on Intel x86_64"
            <<~EOS
              Homebrew does not support this platform as of September 2026
              (announced in August 2025).

              Apple have stopped selling Intel Macs and dropped Intel x86_64 support
              in macOS Golden Gate (27).
              GitHub Actions are dropping macOS Intel x86_64 runners in 2027.
              Homebrew is a non-profit project run entirely by volunteers, not employees.
              As macOS and CI support for Intel x86_64 ends, Homebrew cannot
              continue building or testing for it.
            EOS
          elsif OS::Mac.version.prerelease?
            "Homebrew does not support this pre-release version."
          end
          return if message.blank?

          ::Homebrew::Diagnostic::Finding.new(
            <<~EOS,
              You are using macOS #{version}.
              #{message.chomp}
            EOS
            tier:,
            remediation: macos_bottle_remediation(MacOS.version, intel: ::Hardware::CPU.intel?),
          )
        end

        sig { returns(T.nilable(::Homebrew::Diagnostic::Finding)) }
        def check_if_supported_sdk_available
          return unless ::DevelopmentTools.installed?
          return if MacOS.sdk

          locator = MacOS.sdk_locator

          source = if locator.source == :clt
            return if MacOS::CLT.below_minimum_version? # Handled by other diagnostics.

            update_instructions = MacOS::CLT.update_instructions
            "Command Line Tools (CLT)"
          else
            return if MacOS::Xcode.below_minimum_version? # Handled by other diagnostics.

            update_instructions = MacOS::Xcode.update_instructions
            "Xcode"
          end

          ::Homebrew::Diagnostic::Finding.new(
            <<~EOS,
              Your #{source} does not support macOS #{MacOS.version}.
              It is either outdated or was modified.
            EOS
            remediation: ::Homebrew::Diagnostic::Finding::Remediation.new(
              text: <<~EOS,
                Please update your #{source} or delete it if no updates are available.
                #{update_instructions}
              EOS
            ),
          )
        end
      end
    end
  end
end

Homebrew::Diagnostic::Checks.prepend(OS::Mac::Diagnostic::Checks)
