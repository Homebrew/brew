# typed: strict
# frozen_string_literal: true

module Homebrew
  module Bundle
    class Winget
      sig {
        override.params(
          name:       String,
          id:         T.nilable(String),
          with:       T.nilable(T::Array[String]),
          no_upgrade: T::Boolean,
          verbose:    T::Boolean,
          source:     String,
          options:    Homebrew::Bundle::EntryOption,
        ).returns(T::Boolean)
      }
      def self.preinstall!(name, id: nil, with: nil, no_upgrade: false, verbose: false, source: DEFAULT_SOURCE,
                           **options)
        _ = with
        _ = options

        id ||= name

        unless package_manager_installed?
          raise "Unable to install #{name} WinGet package. winget.exe is not installed."
        end

        if app_installed?(id, source:)
          return true if !no_upgrade && package_outdated?(id, source:)

          puts "Skipping install of #{name} WinGet package. It is already installed." if verbose
          return false
        end

        true
      end

      sig {
        override.params(
          name:       String,
          id:         T.nilable(String),
          with:       T.nilable(T::Array[String]),
          preinstall: T::Boolean,
          no_upgrade: T::Boolean,
          verbose:    T::Boolean,
          force:      T::Boolean,
          source:     String,
          options:    Homebrew::Bundle::EntryOption,
        ).returns(T::Boolean)
      }
      def self.install!(name, id: nil, with: nil, preinstall: true, no_upgrade: false, verbose: false, force: false,
                        source: DEFAULT_SOURCE, **options)
        _ = with
        _ = no_upgrade
        _ = force
        _ = options

        return true unless preinstall

        id ||= name
        winget = package_manager_executable!
        args = [app_installed?(id, source:) ? "upgrade" : "install", "--id", id, "--exact", "--source", source,
                "--accept-source-agreements", "--accept-package-agreements",
                "--disable-interactivity"]
        success, output = run_install_command(winget, args, verbose:, elevated: false)
        if !success && elevation_failure?(output)
          puts "WinGet install for #{name} may require Windows UAC/elevation; retrying elevated."
          success, elevated_output = run_install_command(winget, args, verbose:, elevated: true)
          output = elevated_output.presence || output
        end
        unless success
          report_install_failure(name, id:, source:, output:)
          return false
        end

        unless apps.any? { |app| app.id.casecmp?(id) && app.source == source }
          apps << App.new(id:, name:, source:)
          @packages = nil
        end
        installed_app_records << [id, source] unless installed_app_records.any? do |app_id, app_source|
          app_id.casecmp?(id) && app_source == source
        end
        true
      end

      sig {
        params(
          winget:   Pathname,
          args:     T::Array[String],
          verbose:  T::Boolean,
          elevated: T::Boolean,
        ).returns([T::Boolean, String])
      }
      def self.run_install_command(winget, args, verbose:, elevated:)
        return run_elevated_install_command(winget, args, verbose:) if elevated

        logs = T.let([], T::Array[String])
        success = T.let(false, T::Boolean)
        IO.popen([winget.to_s, *args], err: [:child, :out]) do |pipe|
          while (line = pipe.gets)
            print line if verbose
            logs << line
          end
          Process.wait(pipe.pid)
          success = $CHILD_STATUS.success?
          pipe.close
        end
        [success, logs.join]
      end

      sig { params(output: String).returns(T::Boolean) }
      def self.elevation_failure?(output)
        ELEVATED_INSTALL_FAILURE_PATTERNS.any? { |pattern| output.match?(pattern) }
      end

      sig { params(output: String).returns(T::Boolean) }
      def self.installer_ui_failure?(output)
        INSTALLER_UI_FAILURE_PATTERNS.any? { |pattern| output.match?(pattern) }
      end

      sig { params(name: String, id: String, source: String, output: String).void }
      def self.report_install_failure(name, id:, source:, output:)
        puts "WinGet failed to install #{name} (#{id}) from #{source}."
        if elevation_failure?(output)
          puts "The installer may require Windows UAC/elevation."
          puts "Try installing it from an elevated Windows Terminal:"
          puts "  winget install --id #{id} --exact --source #{source} --disable-interactivity"
        elsif installer_ui_failure?(output)
          puts "The installer appears to require installer UI or user input, which brew bundle does not automate."
          puts "Install it manually from Windows:"
          puts "  winget install --id #{id} --exact --source #{source}"
        else
          puts "Try installing it manually from Windows:"
          puts "  winget install --id #{id} --exact --source #{source}"
        end
      end
    end
  end
end
