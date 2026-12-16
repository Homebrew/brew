# typed: strict
# frozen_string_literal: true

module Cask
  module Caskroom
    sig { params(caskfile: Pathname).void }
    def self.migrate_caskfile_to_json(caskfile)
      require "cask/cask_loader"

      # Parse regular installed JSON so current files can be skipped and useful URL data can survive repairs.
      token = CaskLoader.token_from_path(caskfile)
      installed_json_caskfile = CaskLoader.installed_json_caskfile?(caskfile)
      source_json = CaskLoader.load_installed_json(caskfile)

      source_artifacts = nil
      source_url_specs = nil
      current_json = false
      if source_json
        raw_source_artifacts = source_json["artifacts"]
        raw_source_version = source_json["version"]
        raw_source_url_specs = source_json["url_specs"]
        source_artifacts = raw_source_artifacts if raw_source_artifacts.is_a?(Array)
        source_url_specs = raw_source_url_specs if raw_source_url_specs.is_a?(Hash)

        # Installed JSON only supplements metadata available from the path or receipt: artifacts and version preserve
        # otherwise-lost installed values, while url_specs preserves an artifact's staged source path.
        current_json = (source_json.keys - %w[artifacts url_specs version]).empty? &&
                       (raw_source_artifacts.nil? || !source_artifacts.nil?) &&
                       (raw_source_version.nil? || raw_source_version.is_a?(String)) &&
                       (raw_source_url_specs.nil? || !source_url_specs.nil?)
      end

      # Recover missing receipt and legacy caskfile data before deciding what must be stored in the JSON.
      tab = CaskLoader.load_installed_tab(token)

      cask = begin
        if installed_json_caskfile
          CaskLoader.load_from_installed_caskfile(caskfile)
        else
          CaskLoader.from_path(caskfile)
        end
      rescue CaskInvalidError, CaskUnavailableError, MethodDeprecatedError, JSON::ParserError, NoMethodError,
             TypeError
        nil
      end
      return if current_json && cask && (!source_artifacts.nil? || tab.uninstall_artifacts.present?)
      return if cask&.uninstall_flight_blocks? || tab.uninstall_flight_blocks

      cask ||= CaskLoader.recover_from_installed_caskfile(caskfile, tab:)
      return unless cask

      # Preserve the original version and artifacts whenever the receipt cannot reproduce them.
      version = cask.version.to_s
      uninstall_artifacts = cask.artifacts_list(uninstall_only: true)
      # Keep missing artifacts distinguishable from an intentional empty artifact list.
      return if source_artifacts.nil? && tab.uninstall_artifacts.blank? && uninstall_artifacts.empty?

      installed_json = cask.to_installed_json_hash
      installed_json["url_specs"] ||= source_url_specs if source_url_specs
      receipt_artifacts = tab.uninstall_artifacts.presence
      if receipt_artifacts.nil? || !artifacts_equivalent?(receipt_artifacts, uninstall_artifacts)
        installed_json["artifacts"] ||= uninstall_artifacts
      end
      installed_json["version"] = version if caskfile.dirname.dirname.dirname.basename.to_s != version

      # Replace the old metadata only after the new JSON reloads with the selected version and artifacts.
      json_caskfile = caskfile.dirname/"#{token}.json"
      original_contents = caskfile.read if caskfile == json_caskfile
      json_caskfile.atomic_write(JSON.pretty_generate(installed_json))
      begin
        # Only durable on-disk data may satisfy this check: the API fallback would mask a
        # migrated caskfile that lost its artifacts for as long as the API definition matches.
        migrated_cask = CaskLoader.load_from_installed_caskfile(json_caskfile, api_fallback: false)
        migrated_artifacts = migrated_cask.artifacts_list(uninstall_only: true)
        if migrated_cask.version.to_s != version ||
           !artifacts_equivalent?(migrated_artifacts, uninstall_artifacts)
          raise "migrated Cask metadata differs from the original after preserving version and artifacts"
        end
      rescue
        if original_contents
          json_caskfile.atomic_write(original_contents)
        elsif json_caskfile.exist?
          json_caskfile.unlink
        end
        raise
      end
      caskfile.unlink if caskfile != json_caskfile
    end

    sig { params(first: T::Array[T.anything], second: T::Array[T.anything]).returns(T::Boolean) }
    def self.artifacts_equivalent?(first, second)
      # Installed JSON represents DSL values such as Pathnames and symbols as strings.
      JSON.parse(first.to_json).tally == JSON.parse(second.to_json).tally
    end
  end
end
