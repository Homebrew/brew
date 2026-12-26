# typed: strict
# frozen_string_literal: true

module Cask
  class Cask
    # A stanza name and its arguments (`nil` for a flight block), with an optional `target` path.
    ArtifactEntry = T.type_alias { T::Hash[Symbol, T.nilable(T.any(String, T::Array[T.anything]))] }

    sig { returns(T.nilable(String)) }
    def ruby_source_path
      return @ruby_source_path if defined?(@ruby_source_path)

      return unless (sfp = sourcefile_path)
      return unless (t = tap)

      ruby_source_path = sfp.relative_path_from(t.path).to_s
      @ruby_source_path = T.let(ruby_source_path, T.nilable(String))
    end

    sig { returns(T::Hash[Symbol, T.nilable(String)]) }
    def ruby_source_checksum
      @ruby_source_checksum ||= begin
        sfp = sourcefile_path
        {
          sha256: (Digest::SHA256.file(sfp).hexdigest if sfp),
        }.freeze
      end
    end

    sig { returns(T::Array[String]) }
    def languages
      @languages ||= T.let(dsl!.languages, T.nilable(T::Array[String]))
    end

    sig { returns(T.nilable(String)) }
    def tap_git_head
      @tap_git_head ||= T.let(tap&.git_head, T.nilable(String))
    rescue TapUnavailableError
      nil
    end

    sig { params(cask_struct: Homebrew::API::CaskStruct, tap_git_head: T.nilable(String)).void }
    def populate_from_api!(cask_struct, tap_git_head:)
      raise ArgumentError, "Expected cask to be loaded from the API" unless loaded_from_api?

      @languages = cask_struct.languages
      @language_evaluator = ->(languages) { cask_struct.language(languages) }
      @tap_git_head = tap_git_head
      @ruby_source_path = cask_struct.ruby_source_path
      @ruby_source_checksum = cask_struct.ruby_source_checksum
    end

    sig { returns(T::Hash[String, T.untyped]) }
    def to_installed_json_hash
      json = {}
      only_path = url&.only_path
      json["url_specs"] = { "only_path" => only_path } if only_path.present?
      uninstall_artifacts = artifacts_list(uninstall_only: true)
      if uninstall_artifacts.size < artifacts.size && auto_updates_app?
        # The receipt omits install-only stanzas such as pkg. Keep them for the next self-update comparison.
        json["artifacts"] = artifacts_list
      elsif uninstall_artifacts.empty?
        json["artifacts"] = []
      end
      json
    end

    sig { params(install_only: T::Boolean, uninstall_only: T::Boolean).returns(T::Array[ArtifactEntry]) }
    def artifacts_list(install_only: false, uninstall_only: false)
      artifacts.filter_map do |artifact|
        case artifact
        when Artifact::AbstractFlightBlock
          uninstall_flight_block = artifact.directives.key?(:uninstall_preflight) ||
                                   artifact.directives.key?(:uninstall_postflight)
          next if install_only && uninstall_flight_block
          next if uninstall_only && !uninstall_flight_block

          # Only indicate whether this block is used as we don't load it from the API
          { artifact.summarize.to_sym => nil }
        else
          next if install_only && !artifact.respond_to?(:install_phase)

          zap_artifact = artifact.is_a?(Artifact::Zap)
          uninstall_artifact = artifact.respond_to?(:uninstall_phase) || artifact.respond_to?(:post_uninstall_phase)
          next if uninstall_only && !zap_artifact && !uninstall_artifact

          entry = T.let({ artifact.class.dsl_key => artifact.to_args }, ArtifactEntry)
          entry[:target] = artifact.target.to_s if !uninstall_only && artifact.is_a?(Artifact::Relocated)
          entry
        end
      end
    end

    sig { params(uninstall_only: T::Boolean).returns(T::Array[T::Hash[Symbol, T.untyped]]) }
    def rename_list(uninstall_only: false)
      rename.filter_map do |rename|
        { from: rename.from, to: rename.to }
      end
    end

    private

    sig { returns(T.nilable(T::Hash[Symbol, T.untyped])) }
    def url_specs
      url&.specs.dup.tap do |url_specs|
        case url_specs&.dig(:user_agent)
        when :default
          url_specs.delete(:user_agent)
        when Symbol
          url_specs[:user_agent] = ":#{url_specs[:user_agent]}"
        end
      end
    end
  end
end
