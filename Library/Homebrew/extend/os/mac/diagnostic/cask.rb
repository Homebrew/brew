# typed: strict
# frozen_string_literal: true

module OS
  module Mac
    module Diagnostic
      module Checks
        sig { returns(T.nilable(::Homebrew::Diagnostic::Finding)) }
        def check_cask_software_versions
          super
          add_info "macOS", MacOS.full_version
          add_info "SIP", begin
            csrutil = "/usr/bin/csrutil"
            if File.executable?(csrutil)
              Open3.capture2(csrutil, "status")
                   .first
                   .gsub("This is an unsupported configuration, likely to break in " \
                         "the future and leave your machine in an unknown state.", "")
                   .gsub("System Integrity Protection status: ", "")
                   .delete("\t.")
                   .capitalize
                   .strip
            else
              "N/A"
            end
          end

          nil
        end

        sig { returns(T.nilable(::Homebrew::Diagnostic::Finding)) }
        def check_cask_quarantine_support
          status, check_output = ::Cask::Quarantine.check_quarantine_support

          messages = case status
          when :quarantine_available
            [nil, nil]
          when :xattr_broken
            ["No Cask quarantine support available: there's no working version of `xattr` on this system.", nil]
          when :no_swift
            ["No Cask quarantine support available: there's no available version of `swift` on this system.", nil]
          when :swift_broken_clt
            ["No Cask quarantine support available: Swift is not working due to missing Command Line Tools.", MacOS::CLT.installation_then_reinstall_instructions]
          when :swift_compilation_failed
            msg = <<~EOS
              No Cask quarantine support available: Swift compilation failed.
              This is usually due to a broken or incompatible Command Line Tools installation.
            EOS
            [msg, MacOS::CLT.installation_then_reinstall_instructions]
          when :swift_runtime_error
            msg = <<~EOS
              No Cask quarantine support available: Swift runtime error.
              Your Command Line Tools installation may be broken or incomplete.
            EOS
            [msg, MacOS::CLT.installation_then_reinstall_instructions]
          when :swift_not_executable
            msg = <<~EOS
              No Cask quarantine support available: Swift is not executable.
              Your Command Line Tools installation may be incomplete.
            EOS
            [msg, MacOS::CLT.installation_then_reinstall_instructions]
          when :swift_unexpected_error
            msg = <<~EOS
              No Cask quarantine support available: Swift returned an unexpected error:
              #{check_output}
            EOS
            [msg, nil]
          else
            msg = <<~EOS
              No Cask quarantine support available: unknown reason: #{status.inspect}:
              #{check_output}
            EOS
            [msg, nil]
          end

          message, remediation = messages
          return if message.blank?

          ::Homebrew::Diagnostic::Finding.new(message, remediation:)
        end
      end
    end
  end
end
