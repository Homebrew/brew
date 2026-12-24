# typed: strict
# frozen_string_literal: true

module Homebrew
  module Bundle
    class Cargo
      class << self
        sig { override.returns(T::Array[Crate]) }
        def packages
          packages = @packages
          return packages if packages

          @packages = if (cargo = package_manager_executable) &&
                         (!cargo.to_s.start_with?("/") || cargo.exist?)
            with_env(cargo_env(cargo)) do
              parse_package_list(package_list)
            end
          end
          return [] if @packages.nil?

          @packages
        end

        sig { override.returns(T::Array[Crate]) }
        def installed_packages
          @installed_packages ||= packages.dup
        end

        sig {
          override.params(name: String, with: T.nilable(T::Array[String]), source: T.nilable(String)).returns(T::Boolean)
        }
        def package_outdated?(name, with: nil, source: nil)
          source = normalize_source(source)
          url, _, query = source.to_s.partition("?")
          key, _, ref = query.partition("=")
          return false if key == "rev" && ref.match?(/\A[0-9a-f]{7,40}\z/i)

          cargo = package_manager_executable!
          with_env(cargo_env(cargo)) do
            installed = package_list.each_line
                                    .filter_map { |line| line.match(PACKAGE_LIST_REGEX) }
                                    .find do |match|
              match[:name] == name && normalize_source(match[:origin]) == source
            end
            raise "Missing Cargo version for #{name}" unless installed
            return false if source.nil? && installed[:origin].present?

            if source
              revisions = SystemCommand.run!("git", args: ["ls-remote", "--exit-code", url, *case key
              when "branch" then ["refs/heads/#{ref}"]
              when "tag" then ["refs/tags/#{ref}", "refs/tags/#{ref}^{}"]
              when "rev" then [ref, "refs/heads/#{ref}", "refs/tags/#{ref}", "refs/tags/#{ref}^{}"]
              else ["HEAD"]
              end], env: { "GIT_TERMINAL_PROMPT" => "0" }, print_stderr: false).stdout.lines
              revision = (revisions.find do |line|
                line.split.last&.end_with?("^{}")
              end || revisions.first).to_s.split.first
              installed_revision = installed[:origin].to_s.partition("#").last
              if revision.blank? || installed_revision.blank?
                raise "Missing Cargo Git revision for #{name}"
              end

              !revision.start_with?(installed_revision)
            else
              Version.new(latest_crate_version(cargo, name)) > Version.new(installed[:version].to_s)
            end
          end
        rescue ErrorDuringExecution => e
          opoo "Unable to check #{name} for upgrades. Using the installed version.\n#{e}"
          false
        end

        sig { params(cargo: Pathname, name: String).returns(String) }
        def latest_crate_version(cargo, name)
          search = SystemCommand.run(cargo, args: ["search", "--limit", "1", "--color=never", "--", name],
                                            chdir: HOMEBREW_TEMP, print_stderr: false)
          latest = search.stdout[/\A#{Regexp.escape(name)} = "(\d+\.\d+\.\d+)"/, 1] if search.success?
          unless latest
            version_line = SystemCommand.run!(cargo, args: ["info", "--color=never", name],
                                                     chdir: HOMEBREW_TEMP, print_stderr: false)
                                        .stdout
                                        .lines
                                        .find { |line| line.start_with?("version: ") }
                                        .to_s
            latest = version_line[/\(latest ([^)]+)\)/, 1] || version_line[/\Aversion: (\S+)/, 1]
            unless latest&.match?(/\A\d+\.\d+\.\d+/)
              raise "Invalid Cargo version for #{name}: #{version_line.inspect}"
            end
          end

          latest
        end

        sig { returns(String) }
        def package_list
          command_output(package_manager_executable!, args: ["install", "--list"], print_stderr: true)
        end
        private :package_list

        sig { params(name: String, source: T.nilable(String)).returns(Crate) }
        def crate_record(name, source: nil)
          { name: name.strip, source: normalize_source(source) }
        end
        private :crate_record

        sig {
          override.params(
            name:   String,
            with:   T.nilable(T::Array[String]),
            source: T.nilable(String),
          ).returns(T::Boolean)
        }
        def package_installed?(name, with: nil, source: nil)
          installed_packages.include?(package_record(name, with:, source:))
        end

        sig { params(output: String).returns(T::Array[Crate]) }
        def parse_package_list(output)
          output.each_line.filter_map do |line|
            match = line.match(PACKAGE_LIST_REGEX)
            next if match.nil?

            name = match[:name]
            next if name.nil?

            { name:, source: normalize_source(match[:origin]) }
          end.uniq
        end
        private :parse_package_list
      end
    end
  end
end
