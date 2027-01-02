# typed: strict
# frozen_string_literal: true

require "package_json"

module Cask
  # Only these data-only stanzas can enter the API struct generator from a tap.
  module TapJSON
    ARTIFACTS = %w[app binary font manpage zap].freeze
    private_constant :ARTIFACTS

    sig { params(source: String, path: Pathname).returns(Homebrew::PackageJSON::Data) }
    def self.parse(source, path:)
      data = Homebrew::PackageJSON.decode(source, jsonc: true)
      Homebrew::PackageJSON.validate!(data, path:, identity: "token", keys: %w[
        name depends_on artifacts auto_updates
      ])
      if data.key?("name") && Homebrew::PackageJSON.strings(data["name"], "name").empty?
        raise ArgumentError, "Missing cask name"
      end
      if data.key?("auto_updates") && [true, false].exclude?(data["auto_updates"])
        raise ArgumentError, "Expected a boolean for auto_updates"
      end

      validate_dependencies(data.fetch("depends_on", {}))
      artifacts = data.fetch("artifacts")
      raise ArgumentError, "Expected an array of artifacts" unless artifacts.is_a?(Array)

      artifacts.each { |artifact| validate_artifact(artifact) }
      raise ArgumentError, "Missing installable artifact" if artifacts.all? { |a| a.key?("zap") }

      data
    end

    sig { params(value: Object).void }
    private_class_method def self.validate_dependencies(value)
      dependencies = Homebrew::PackageJSON.object(value, keys: %w[macos linux formula cask])
      if dependencies.key?("macos") && dependencies.key?("linux")
        raise ArgumentError, "Cannot require both macOS and Linux"
      end

      dependencies.each do |key, dependency|
        if %w[macos linux].include?(key)
          Homebrew::PackageJSON.object(dependency, keys: [])
        else
          names = Homebrew::PackageJSON.strings(dependency, key)
          raise ArgumentError, "Missing #{key} dependency" if names.empty?

          names.each do |name|
            raise ArgumentError, "Invalid dependency: #{name}" unless ::Utils::Path.valid_package_name?(name)
          end
        end
      end
    end

    sig { params(value: Object).void }
    private_class_method def self.validate_artifact(value)
      artifact = Homebrew::PackageJSON.object(value, keys: ARTIFACTS)
      raise ArgumentError, "Expected one artifact per object" unless artifact.one?

      key = artifact.keys.fetch(0)
      args = artifact.fetch(key)
      return if key == "zap" && args == []

      path = Homebrew::PackageJSON.strings(args, key)
      raise ArgumentError, "Expected one path for #{key}" if key == "zap" || !path.one?

      source = path.fetch(0)
      source = source.delete_prefix("$APPDIR/") if key == "binary"
      invalid = source.empty? || source.start_with?("/", "~") || source.include?("$")
      invalid ||= source.split("/", -1).intersect?(["", ".", ".."])
      return unless invalid

      raise ArgumentError, "Invalid #{key} source path"
    end
  end
end
