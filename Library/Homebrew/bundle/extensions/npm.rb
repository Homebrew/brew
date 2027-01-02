# typed: strict
# frozen_string_literal: true

require "bundle/extensions/extension"
require "language/node"

module Homebrew
  module Bundle
    class Npm < Extension
      sig { override.returns(Symbol) }
      def self.type = :npm

      sig { override.returns(String) }
      def self.check_label = "npm Package"

      sig { override.returns(String) }
      def self.banner_name = "npm packages"

      sig { override.void }
      def self.reset!
        @packages = T.let(nil, T.nilable(T::Array[String]))
        @installed_packages = T.let(nil, T.nilable(T::Array[String]))
        @outdated_packages = T.let({}, T.nilable(T::Hash[T.nilable(T::Array[String]), T::Array[String]]))
      end

      sig { override.returns(T.nilable(String)) }
      def self.cleanup_heading
        banner_name
      end

      sig { override.returns(String) }
      def self.package_manager_name
        "node"
      end

      sig { override.returns(T.nilable(Pathname)) }
      def self.package_manager_executable
        which("npm", ORIGINAL_PATHS)
      end

      sig { override.params(executable: Pathname).returns(T::Hash[String, String]) }
      def self.package_manager_env(executable)
        { "PATH" => "#{executable.dirname}:#{ORIGINAL_PATHS.join(":")}" }
      end

      sig { override.params(name: String, _options: Homebrew::Bundle::EntryOptions).returns(String) }
      def self.install_verb(name = "", _options = {})
        package_installed?(name) ? "Upgrading" : "Installing"
      end

      sig {
        override.params(
          name:         String,
          with:         T.nilable(T::Array[String]),
          npm_packages: T.nilable(T::Array[String]),
          no_upgrade:   T::Boolean,
          verbose:      T::Boolean,
          options:      Homebrew::Bundle::EntryOption,
        ).returns(T::Boolean)
      }
      def self.preinstall!(name, with: nil, npm_packages: nil, no_upgrade: false, verbose: false, **options)
        return super if no_upgrade || !package_installed?(name, with:)

        outdated_packages(npm_packages || [name]).include?(name) || super
      end

      sig {
        override.params(
          name:       String,
          with:       T.nilable(T::Array[String]),
          preinstall: T::Boolean,
          no_upgrade: T::Boolean,
          verbose:    T::Boolean,
          force:      T::Boolean,
          options:    Homebrew::Bundle::EntryOption,
        ).returns(T::Boolean)
      }
      def self.install!(name, with: nil, preinstall: true, no_upgrade: false, verbose: false, force: false, **options)
        return super if !preinstall || !package_installed?(name, with:)

        puts "Upgrading #{name} #{package_description}. It is installed but not up-to-date." if verbose
        install_package!(name, with:, verbose:)
      end

      sig { override.params(_name: String, _options: Homebrew::Bundle::EntryOptions).returns(T::Boolean) }
      def self.batch_installable?(_name, _options = {})
        true
      end

      sig { override.params(entries: T::Array[Dsl::Entry], verbose: T::Boolean).returns(T::Boolean) }
      def self.install_batch!(entries, verbose: false)
        Bundle.system(package_manager_executable!.to_s, "install", *Language::Node.npm_install_security_args,
                      "-g", *entries.map(&:name), verbose:)
      end

      sig {
        override.params(
          name:    String,
          with:    T.nilable(T::Array[String]),
          verbose: T::Boolean,
        ).returns(T::Boolean)
      }
      def self.install_package!(name, with: nil, verbose: false)
        _ = with

        npm = package_manager_executable!

        Bundle.system(npm.to_s, "install", *Language::Node.npm_install_security_args, "-g", name, verbose:)
      end

      sig { override.params(name: String, executable: Pathname).returns(T::Boolean) }
      def self.uninstall_package!(name, executable: Pathname.new(""))
        Bundle.system(executable.to_s, "uninstall", "-g", name, verbose: false)
      end

      sig { override.params(entries: T::Array[Dsl::Entry]).returns(T::Array[String]) }
      def format_checkable(entries)
        names = checkable_entries(entries).map(&:name)
        @requested_packages = T.let(names, T.nilable(T::Array[String]))
        names
      end

      sig { override.params(package: Object, no_upgrade: T::Boolean).returns(String) }
      def failure_reason(package, no_upgrade:)
        return super if no_upgrade || !self.class.package_installed?(self.class.dump_name(package))

        "#{self.class.check_label} #{self.class.dump_name(package)} needs to be upgraded."
      end

      sig { override.params(package: Object, no_upgrade: T::Boolean).returns(T::Boolean) }
      def installed_and_up_to_date?(package, no_upgrade: false)
        return false unless super

        no_upgrade || self.class.outdated_packages(@requested_packages).exclude?(self.class.dump_name(package))
      end

      class << self
        sig { override.returns(T::Array[String]) }
        def packages
          packages = @packages
          return packages if packages

          @packages = if (npm = package_manager_executable) &&
                         (!npm.to_s.start_with?("/") || npm.exist?)
            with_env(package_manager_env(npm)) do
              listed_package_names(npm)
            end
          end
          return [] if @packages.nil?

          @packages
        end

        sig { override.returns(T::Array[String]) }
        def installed_packages
          @installed_packages ||= packages.dup
        end

        sig { params(names: T.nilable(T::Array[String])).returns(T::Array[String]) }
        def outdated_packages(names = nil)
          @outdated_packages ||= {}
          return @outdated_packages.fetch(names) if @outdated_packages.key?(names)
          return [] unless (npm = package_manager_executable)

          @outdated_packages[names] = with_env(package_manager_env(npm)) do
            requested = names & installed_packages if names
            next [] if requested && requested.empty?

            outdated_package_names(npm, requested)
          end
        end

        private

        sig {
          params(npm: Pathname, command: String, names: T.nilable(T::Array[String]))
            .returns([SystemCommand::Result, T::Hash[String, Object]])
        }
        def inventory_json(npm, command, names = nil)
          args = [command, "-g", "--depth=0", "--json"]
          args.push("--", *names) if names
          result = SystemCommand.run(npm, args:, print_stderr: false)
          result.assert_success! unless [0, 1].include?(result.exit_status)

          begin
            json = JSON.parse(result.stdout)
          rescue JSON::ParserError
            result.assert_success!
            raise "Invalid npm #{command} inventory: expected JSON"
          end

          unless json.is_a?(Hash)
            result.assert_success!
            raise "Invalid npm #{command} inventory: unexpected JSON structure"
          end

          [result, json]
        end

        sig { params(npm: Pathname).returns(T::Array[String]) }
        def listed_package_names(npm)
          result, json = inventory_json(npm, "list")
          dependencies = json.fetch("dependencies", {})
          valid = if result.exit_status == 1
            error = json["error"]
            json["dependencies"].is_a?(Hash) && error.is_a?(Hash) && error["code"] == "ELSPROBLEMS"
          else
            !json.key?("error")
          end

          if !dependencies.is_a?(Hash) || !valid
            result.assert_success!
            raise "Invalid npm list inventory: unexpected JSON structure"
          end

          dependencies = dependencies.reject do |_, metadata|
            metadata.is_a?(Hash) && metadata["missing"] == true
          end

          dependencies.keys.reject { |name| name == "npm" }
        end

        sig { params(npm: Pathname, names: T.nilable(T::Array[String])).returns(T::Array[String]) }
        def outdated_package_names(npm, names)
          result, json = inventory_json(npm, "outdated", names)
          result.assert_success! if json.empty?

          # Named queries also report outdated nested copies of a global package.
          root = File.realpath(command_output(npm, args: ["root", "-g"]).chomp) if names && json.present?
          json.filter_map do |name, value|
            records = value.is_a?(Array) ? value : [value]
            valid = valid_outdated_records?(records, root)
            unless valid
              result.assert_success!
              raise "Invalid npm outdated inventory: unexpected JSON structure"
            end
            next if name == "npm"
            next if root && records.none? { |record| record["location"] == File.join(root, name) }

            name
          end
        end

        sig { params(records: T::Array[Object], root: T.nilable(String)).returns(T::Boolean) }
        def valid_outdated_records?(records, root)
          records.present? && records.all? do |record|
            record.is_a?(Hash) && record.values_at("wanted", "latest").all?(String) &&
              (!root || record["location"].is_a?(String))
          end
        end
      end
    end
  end
end
