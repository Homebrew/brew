# typed: strict
# frozen_string_literal: true

module Homebrew
  module Bundle
    class Winget
      class << self
        sig { override.returns(T.nilable(Pathname)) }
        def package_manager_executable
          return unless OS.wsl?

          which("winget.exe", ORIGINAL_PATHS) || windows_apps_executables.find(&:executable?)
        end

        sig { returns(T::Array[Pathname]) }
        def windows_apps_executables
          [
            ENV.fetch("LOCALAPPDATA", nil)&.+("\\Microsoft\\WindowsApps\\winget.exe"),
            ENV.fetch("USERPROFILE", nil)&.+("\\AppData\\Local\\Microsoft\\WindowsApps\\winget.exe"),
            windows_local_appdata&.+("\\Microsoft\\WindowsApps\\winget.exe"),
          ].compact.uniq.filter_map do |path|
            windows_path_to_wsl_path(path) if path.exclude?("%")
          end
        end

        sig { returns(T.nilable(String)) }
        def windows_local_appdata
          cmd = which("cmd.exe", ORIGINAL_PATHS) || Pathname.new("/mnt/c/Windows/System32/cmd.exe")
          return unless cmd.executable?

          Utils.popen_read_text(cmd, "/d", "/c", "echo", "%LOCALAPPDATA%", err: File::NULL).strip.presence
        end

        sig { params(path: String).returns(T.nilable(Pathname)) }
        def windows_path_to_wsl_path(path)
          path = path.tr("\\", "/")
          return Pathname.new(path) if path.start_with?("/")

          match = path.match(%r{\A(?<drive>[A-Za-z]):/(?<relative_path>.+)\z})
          return if match.nil?

          drive = match[:drive]
          relative_path = match[:relative_path]
          return if drive.nil? || relative_path.nil?

          Pathname.new("/mnt/#{drive.downcase}/#{relative_path}")
        end

        sig { params(path: String).returns(String) }
        def windows_export_path(path)
          wslpath = which("wslpath", ORIGINAL_PATHS)
          return path if wslpath.nil?

          Utils.safe_popen_read(wslpath, "-w", path, err: :close).chomp.presence || path
        rescue ErrorDuringExecution
          path
        end

        sig { params(path: String).returns(String) }
        def inventory_windows_path(path)
          return path if absolute_windows_path?(path)
          raise "Invalid WinGet inventory path: #{path}" unless path.start_with?("/")

          wslpath = which("wslpath", ORIGINAL_PATHS)
          raise "WinGet inventory requires wslpath for Windows path conversion" if wslpath.nil?

          converted = command_output(wslpath, args: ["-w", path]).chomp
          raise "Invalid Windows path from wslpath" unless absolute_windows_path?(converted)

          converted
        end
        private :inventory_windows_path

        sig { params(path: String).returns(T::Boolean) }
        def absolute_windows_path?(path)
          path_with_forward_slashes = path.tr("\\", "/")
          return true if path_with_forward_slashes.match?(%r{\A[A-Za-z]:/})

          # Check the original prefix so Linux paths beginning with // still require conversion.
          return false unless path.start_with?("\\\\")

          path_with_forward_slashes.match?(%r{\A//[^/]+/[^/]+})
        end
        private :absolute_windows_path?

        sig { params(winget: Pathname, args: T::Array[String]).returns([Pathname, String]) }
        def prepare_inventory_command(winget, args:)
          powershell = which("powershell.exe", ORIGINAL_PATHS) ||
                       Pathname.new("/mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe")
          raise "WinGet inventory requires Windows PowerShell 5.1 (powershell.exe)" unless powershell.executable?

          quoted_winget = powershell_quote(inventory_windows_path(winget.to_s))
          quoted_args = args.map { |arg| powershell_quote(arg) }.join(" ")
          script = <<~POWERSHELL
            trap { [Console]::Error.WriteLine($_); exit 1 }
            [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)

            $LASTEXITCODE = $null
            & #{quoted_winget} #{quoted_args}
            $nativeStatus = $LASTEXITCODE

            if ($nativeStatus -isnot [int]) {
              [Console]::Error.WriteLine('WinGet did not return a valid native exit status')
              exit 1
            }

            $nativeCode = [long]$nativeStatus -band [uint32]::MaxValue
            if ($nativeCode -eq 0) { exit 0 }
          POWERSHELL

          [powershell, script]
        end
        private :prepare_inventory_command

        sig { params(powershell: Pathname, script: String).returns(String) }
        def run_inventory_script(powershell, script)
          script += <<~POWERSHELL
            [Console]::Error.WriteLine(('WinGet failed with native exit code 0x{0:X8}' -f $nativeCode))
            exit 1
          POWERSHELL

          command_output(powershell, args: ["-NoProfile", "-NonInteractive", "-Command", script])
        end
        private :run_inventory_script

        sig { params(winget: Pathname, args: T::Array[String], verbose: T::Boolean).returns([T::Boolean, String]) }
        def run_elevated_install_command(winget, args, verbose:)
          powershell = which("powershell.exe", ORIGINAL_PATHS) ||
                       Pathname.new("/mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe")
          return [false, "powershell.exe is not available.\n"] unless powershell.executable?

          winget_path = winget.to_s.include?("/") ? windows_export_path(winget.to_s) : winget.to_s
          argument_list = args.map { |arg| powershell_quote(arg) }.join(", ")
          script = <<~POWERSHELL
            $startProcessArgs = @{
              FilePath = #{powershell_quote(winget_path)}
              ArgumentList = @(#{argument_list})
              Verb = 'RunAs'
              Wait = $true
              PassThru = $true
            }
            $process = Start-Process @startProcessArgs
            $process.WaitForExit()
            exit $process.ExitCode
          POWERSHELL

          [Bundle.system(powershell, "-NoProfile", "-Command", script, verbose:), ""]
        end

        sig { params(value: String).returns(String) }
        def powershell_quote(value)
          # Escape smart quotes because PowerShell treats them as delimiters.
          escaped_value = value.gsub(/['\u2018-\u201B]/) { |quote| quote * 2 }
          "'#{escaped_value}'"
        end
      end
    end
  end
end
