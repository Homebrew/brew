# typed: strict
# frozen_string_literal: true

module Homebrew
  module Bundle
    class Npm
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
        private :inventory_json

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
        private :listed_package_names

        sig { params(npm: Pathname, names: T.nilable(T::Array[String])).returns(T::Array[String]) }
        def outdated_package_names(npm, names)
          result, json = inventory_json(npm, "outdated", names)
          result.assert_success! if json.empty?

          # Named queries also report outdated nested copies of a global package.
          root = File.realpath(command_output(npm, args: ["root", "-g"]).chomp) if names && json.present?
          json.filter_map do |name, value|
            records = value.is_a?(Array) ? value : [value]
            valid = records.present? && records.all? do |record|
              record.is_a?(Hash) && record.values_at("wanted", "latest").all?(String) &&
                (!root || record["location"].is_a?(String))
            end
            unless valid
              result.assert_success!
              raise "Invalid npm outdated inventory: unexpected JSON structure"
            end
            next if name == "npm"
            next if root && records.none? { |record| record["location"] == File.join(root, name) }

            name
          end
        end
        private :outdated_package_names
      end
    end
  end
end
