# typed: strict
# frozen_string_literal: true

module OS
  module Mac
    module Diagnostic
      module Checks
        sig { returns(T.nilable(::Homebrew::Diagnostic::Finding)) }
        def check_xcode_up_to_date
          return unless MacOS::Xcode.outdated?

          # avoid duplicate very similar messages
          return if MacOS::Xcode.below_minimum_version?

          # CI images are going to end up outdated so don't complain when
          # `brew test-bot` runs `brew doctor` in the CI for the Homebrew/brew
          # repository. This only needs to support whatever CI providers
          # Homebrew/brew is currently using.
          return if GitHub::Actions.env_set?

          remediation = <<~EOS
            Update to Xcode #{MacOS::Xcode.latest_version} or delete the old version.
            #{MacOS::Xcode.update_instructions}
          EOS

          if OS::Mac.version.prerelease?
            current_path = Utils.popen_read("/usr/bin/xcode-select", "-p")
            remediation += <<~EOS
              If #{MacOS::Xcode.latest_version} is installed, you may need to:
                sudo xcode-select --switch /Applications/Xcode.app
              Current developer directory is:
                #{current_path}
            EOS
          end

          ::Homebrew::Diagnostic::Finding.new(
            "A newer Xcode release is available. You have Xcode #{MacOS::Xcode.version}.",
            tier:        2,
            remediation:,
          )
        end

        sig { returns(T.nilable(::Homebrew::Diagnostic::Finding)) }
        def check_clt_up_to_date
          return unless MacOS::CLT.outdated?

          # avoid duplicate very similar messages
          return if MacOS::CLT.below_minimum_version?

          # CI images are going to end up outdated so don't complain when
          # `brew test-bot` runs `brew doctor` in the CI for the Homebrew/brew
          # repository. This only needs to support whatever CI providers
          # Homebrew/brew is currently using.
          return if GitHub::Actions.env_set?

          ::Homebrew::Diagnostic::Finding.new(
            "A newer Command Line Tools release is available.",
            tier:        2,
            remediation: MacOS::CLT.update_instructions,
          )
        end

        sig { returns(T.nilable(::Homebrew::Diagnostic::Finding)) }
        def check_xcode_minimum_version
          return unless MacOS::Xcode.below_minimum_version?

          xcode = MacOS::Xcode.version.to_s
          xcode += " => #{MacOS::Xcode.prefix}" unless MacOS::Xcode.default_prefix?

          ::Homebrew::Diagnostic::Finding.new(
            <<~EOS,
              Xcode #{xcode} at #{MacOS::Xcode.bundle_path} is below the minimum supported version.
            EOS
            remediation: <<~EOS,
              Update to Xcode #{MacOS::Xcode.latest_version} or delete the old version.
              #{MacOS::Xcode.update_instructions}
            EOS
          )
        end

        sig { returns(T.nilable(::Homebrew::Diagnostic::Finding)) }
        def check_clt_minimum_version
          return unless MacOS::CLT.below_minimum_version?

          ::Homebrew::Diagnostic::Finding.new(
            <<~EOS,
              Your Command Line Tools are below the minimum supported version.
            EOS
            remediation: MacOS::CLT.update_instructions,
          )
        end

        sig { returns(T.nilable(::Homebrew::Diagnostic::Finding)) }
        def check_if_xcode_needs_clt_installed
          return unless MacOS::Xcode.needs_clt_installed?

          ::Homebrew::Diagnostic::Finding.new(
            <<~EOS,
              Xcode alone is not sufficient on #{MacOS.version.pretty_name}.
            EOS
            remediation: ::DevelopmentTools.installation_instructions,
          )
        end

        sig { returns(T.nilable(::Homebrew::Diagnostic::Finding)) }
        def check_xcode_prefix
          prefix = MacOS::Xcode.prefix
          return if prefix.nil?
          return unless prefix.to_s.include?(" ")

          ::Homebrew::Diagnostic::Finding.new(
            <<~EOS,
              Xcode is installed to a directory with a space in the name.
              This will cause some formulae to fail to build.
            EOS
          )
        end

        sig { returns(T.nilable(::Homebrew::Diagnostic::Finding)) }
        def check_xcode_prefix_exists
          prefix = MacOS::Xcode.prefix
          return if prefix.nil? || prefix.exist?

          ::Homebrew::Diagnostic::Finding.new(
            <<~EOS,
              The directory Xcode is reportedly installed to doesn't exist:
                #{prefix}
            EOS
            remediation: <<~EOS,
              You may need to `xcode-select` the proper path if you have moved Xcode.
            EOS
          )
        end

        sig { returns(T.nilable(::Homebrew::Diagnostic::Finding)) }
        def check_xcode_select_path
          return if MacOS::CLT.installed?
          return unless MacOS::Xcode.installed?
          return if File.file?("#{MacOS.active_developer_dir}/usr/bin/xcodebuild")

          path = MacOS::Xcode.bundle_path
          path = "/Developer" if path.nil? || !path.directory?
          commands = ["sudo xcode-select --switch #{path}"]
          ::Homebrew::Diagnostic::Finding.new(
            <<~EOS,
              Your Xcode is configured with an invalid path.
            EOS
            remediation: ::Homebrew::Diagnostic::Finding::Remediation.new(
              text:     append_indented_list(commands, <<~EOS),
                You should change it to the correct path:
              EOS
              commands:,
            ),
          )
        end

        sig { returns(T.nilable(::Homebrew::Diagnostic::Finding)) }
        def check_xcode_license_approved
          # If the user installs Xcode-only, they have to approve the
          # license or no "xc*" tool will work.
          return unless Utils.popen_read_text("/usr/bin/xcrun", "--find", "clang", err: :out).include?("license")
          return if $CHILD_STATUS.success?

          commands = ["sudo xcodebuild -license"]
          ::Homebrew::Diagnostic::Finding.new(
            <<~EOS,
              You have not agreed to the Xcode license.
            EOS
            remediation: ::Homebrew::Diagnostic::Finding::Remediation.new(
              text:     append_indented_list(commands, <<~EOS),
                Agree to the license by opening Xcode.app or running:
              EOS
              commands:,
            ),
          )
        end
      end
    end
  end
end
