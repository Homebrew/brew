# typed: strict
# frozen_string_literal: true

module Homebrew
  module Bundle
    class Go
      class << self
        sig { override.returns(T::Array[String]) }
        def packages
          packages = @packages
          return packages if packages

          @packages = if (go = package_manager_executable)
            # Go uses `command-line-arguments` for binaries built from source files rather than a package.
            # These binaries have no package path that Bundle can reinstall.
            # https://github.com/golang/go/issues/36043
            discovered_binaries(go).values.reject { |path| path == "command-line-arguments" }.uniq
          else
            []
          end
        end

        sig { params(go: Pathname).returns(T::Hash[String, String]) }
        def discovered_binaries(go)
          ENV["GOBIN"] = ENV.fetch("HOMEBREW_GOBIN", nil)
          ENV["GOPATH"] = ENV.fetch("HOMEBREW_GOPATH", nil)

          gobin = command_output(go, args: ["env", "GOBIN"], print_stderr: true).chomp
          gopath = command_output(go, args: ["env", "GOPATH"], print_stderr: true).chomp
          bin_dir = gobin.empty? ? "#{gopath}/bin" : gobin

          begin
            entries = Dir.children(bin_dir).sort
          rescue Errno::ENOENT
            return {}
          end

          entries.each_with_object({}) do |entry, binaries|
            next if entry.start_with?(".")

            binary = File.join(bin_dir, entry)
            next unless File.executable?(binary)
            next if File.directory?(binary) || File.symlink?(binary)

            path = binary_package_path(go, binary)
            binaries[binary] = path if path
          end
        end
        private :discovered_binaries

        sig { params(go: Pathname, binary: String).returns(T.nilable(String)) }
        def binary_package_path(go, binary)
          result = SystemCommand.run(go, args: ["version", "-m", binary], print_stderr: false)
          if result.exit_status == 1 && result.stdout.empty?
            NON_GO_EXECUTABLE_ERRORS.each do |diagnostic|
              if result.stderr.chomp == "#{binary}: could not read Go build info from #{binary}: #{diagnostic}"
                return nil
              end
            end
          end

          result.assert_success!

          path_line = result.stdout.each_line.find { |line| line.start_with?("\tpath\t") }
          return unless path_line

          path = path_line.delete_prefix("\tpath\t").chomp
          if path.empty? || path.match?(/\s/)
            raise "Invalid Go package path for #{binary.inspect}: #{path.inspect}"
          end

          path
        end
        private :binary_package_path
      end
    end
  end
end
