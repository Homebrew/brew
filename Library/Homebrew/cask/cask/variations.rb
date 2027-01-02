# typed: strict
# frozen_string_literal: true

module Cask
  class Cask
    CaskHash = T.type_alias { T::Hash[String, T.untyped] }
    private_constant :CaskHash

    sig { returns(CaskHash) }
    def to_h
      {
        "token"                           => token,
        "full_token"                      => full_name,
        "old_tokens"                      => old_tokens,
        "tap"                             => tap&.name,
        "name"                            => name,
        "desc"                            => desc,
        "homepage"                        => homepage,
        "url"                             => url,
        "url_specs"                       => url_specs,
        "version"                         => version,
        "autobump"                        => autobump?,
        "no_autobump_message"             => no_autobump_message,
        "skip_livecheck"                  => livecheck.skip?,
        **installation_info,
        "sha256"                          => sha256,
        "artifacts"                       => artifacts_list,
        # Conditional built-in caveats depend on the current machine so are
        # stored as separate booleans (e.g. `caveats_rosetta`) instead.
        "caveats"                         => Tty.strip_ansi(caveats_object.to_s_without_conditional).presence,
        "caveats_rosetta"                 => caveats_object.invoked?(:requires_rosetta) || nil,
        "depends_on"                      => depends_on,
        "conflicts_with"                  => conflicts_with,
        "container"                       => container&.pairs,
        "rename"                          => rename_list,
        "auto_updates"                    => auto_updates,
        "deprecated"                      => deprecated?,
        "deprecation_date"                => deprecation_date,
        "deprecation_reason"              => deprecation_reason,
        "deprecation_replacement_formula" => deprecation_replacement_formula,
        "deprecation_replacement_cask"    => deprecation_replacement_cask,
        "deprecate_args"                  => deprecate_args,
        "disabled"                        => disabled?,
        "disable_date"                    => disable_date,
        "disable_reason"                  => disable_reason,
        "disable_replacement_formula"     => disable_replacement_formula,
        "disable_replacement_cask"        => disable_replacement_cask,
        "disable_args"                    => disable_args,
        "tap_git_head"                    => tap_git_head,
        "languages"                       => languages,
        "ruby_source_path"                => ruby_source_path,
        "ruby_source_checksum"            => ruby_source_checksum,
        **dsl!.unavailable_metadata,
      }
    end

    HASH_KEYS_TO_SKIP = %w[outdated installed pinned pinned_version versions].freeze
    private_constant :HASH_KEYS_TO_SKIP

    sig { returns(CaskHash) }
    def to_hash_with_variations
      if loaded_from_internal_api?
        raise UsageError, "Cannot call #to_hash_with_variations on casks loaded from the internal API"
      end

      if loaded_from_api? && (json_cask = api_source) && CoreCaskTap.instance.use_api?
        return json_cask.merge("token" => token, **installation_info)
      end

      hash = to_h_with_language_variations
      variations = {}
      supported_platforms = []
      if dsl!.on_system_blocks_exist?
        begin
          OnSystem::VALID_OS_ARCH_TAGS.each do |bottle_tag|
            next if skip_macos_variation?(bottle_tag)

            refresh_for_tag(bottle_tag) do
              supported_platforms << bottle_tag.to_sym if platform_supported?(bottle_tag)

              variation = variation_fields(to_h_with_language_variations, hash)
              variations[bottle_tag.to_sym] = variation if variation.present?
            end
          end
        ensure
          refresh
        end
      else
        supported_platforms = OnSystem::VALID_OS_ARCH_TAGS.filter_map do |bottle_tag|
          bottle_tag.to_sym if platform_supported?(bottle_tag)
        end
      end

      hash["variations"] = variations
      hash["supported_platforms"] = supported_platforms
      hash
    end

    sig { returns(CaskHash) }
    def to_h_with_language_variations
      language_groups = dsl!.language_groups
      return to_h if language_groups.empty?

      default_language_group = dsl!.default_language_group
      raise CaskInvalidError.new(self, "No default language specified.") if default_language_group.nil?

      original_config = config
      language_hashes = language_groups.to_h do |languages|
        localised_config = original_config.dup
        localised_config.explicit = original_config.explicit.dup
        localised_config.languages = [languages.fetch(0)]
        self.config = localised_config
        [languages, [to_h, dsl!.language_eval]]
      end
      hash = language_hashes.fetch(default_language_group).first
      hash["language_variations"] = language_hashes.map do |languages, (language_hash, value)|
        variation = {
          "languages" => languages,
          "default"   => languages == default_language_group,
          "value"     => value,
        }
        variation.merge(variation_fields(language_hash, hash))
      end
      hash
    ensure
      self.config = original_config if original_config
    end

    private

    sig { params(bottle_tag: ::Utils::Bottles::Tag).returns(T::Boolean) }
    def skip_macos_variation?(bottle_tag)
      macos_requirements = [depends_on.macos, depends_on.maximum_macos].compact
      bottle_tag.macos? &&
        macos_requirements.present? &&
        !dsl!.depends_on_set_in_block? &&
        macos_requirements.any? do |requirement|
          # Avoid recursive equality between cached version-comparison keys across casks.
          !requirement.allows?(MacOSVersion.from_symbol(bottle_tag.system))
        end
    end

    sig { params(values: CaskHash, base: CaskHash).returns(CaskHash) }
    def variation_fields(values, base)
      values.reject { |key, value| HASH_KEYS_TO_SKIP.include?(key) || value.to_s == base[key].to_s }
    end
  end
end
