# typed: strict
# frozen_string_literal: true

require "autobump"
require "cask/url"
require "utils/output"
require "api/cask/attributes"

module Homebrew
  module API
    module Cask
      # Methods for generating CaskStruct instances from API data.
      module CaskStructGenerator
        include ::Utils::Output::Mixin
        extend ::Utils::Output::Mixin

        module_function

        # NOTE: this will be used to load installed cask JSON files,
        # so it must never fail with older JSON API versions
        sig {
          params(
            artifacts:            T.nilable(T::Array[::Cask::Cask::ArtifactEntry]),
            auto_updates:         T.nilable(T::Boolean),
            caveats:              T.nilable(String),
            caveats_rosetta:      T.nilable(T::Boolean),
            conflicts_with:       T.nilable(T.any(T::Hash[Symbol, T::Array[String]], ::Cask::DSL::ConflictsWith)),
            container:            T.nilable(T::Hash[Symbol, T.any(String, Symbol)]),
            depends_on:           T.nilable(T.any(T::Hash[Symbol, T.untyped], ::Cask::DSL::DependsOn)),
            deprecate_args:       T.nilable(T::Hash[Symbol, T.nilable(T.any(String, Symbol))]),
            desc:                 T.nilable(String),
            disable_args:         T.nilable(T::Hash[Symbol, T.nilable(T.any(String, Symbol))]),
            homepage:             T.nilable(String),
            language_variations:  T.nilable(T::Array[T::Hash[Symbol, T.untyped]]),
            languages:            T.nilable(T::Array[String]),
            name:                 T.nilable(T::Array[String]),
            no_autobump_message:  T.nilable(T.any(String, Symbol)),
            rename:               T.nilable(T::Array[T::Hash[Symbol, String]]),
            ruby_source_checksum: T.nilable(T::Hash[Symbol, T.nilable(String)]),
            ruby_source_path:     T.nilable(String),
            sha256:               T.nilable(T.any(String, Symbol, Checksum)),
            supported_platforms:  T.nilable(T::Array[T.any(String, Symbol)]),
            tap:                  T.nilable(String),
            url:                  T.nilable(T.any(String, ::Cask::URL)),
            url_specs:            T.nilable(T::Hash[Symbol, T.untyped]),
            variations:           T.nilable(T::Hash[Symbol, T::Hash[Symbol, T.untyped]]),
            version:              T.nilable(T.any(String, Symbol)),
            bottle_tag:           Utils::Bottles::Tag,
            ignore_types:         T::Boolean,
            _unused:              T.anything,
          ).returns(CaskStruct)
        }
        def generate_cask_struct_hash(
          artifacts: nil, auto_updates: nil, caveats: nil, caveats_rosetta: nil, conflicts_with: nil,
          container: nil, depends_on: nil, deprecate_args: nil, desc: nil, disable_args: nil, homepage: nil,
          language_variations: nil, languages: nil, name: nil, no_autobump_message: nil, rename: nil,
          ruby_source_checksum: nil, ruby_source_path: nil, sha256: nil, supported_platforms: nil, tap: nil,
          url: nil, url_specs: nil, variations: nil, version: nil,
          bottle_tag: Homebrew::SimulateSystem.current_tag, ignore_types: false, **_unused
        )
          cask_args = {
            artifacts:, auto_updates:, caveats:, caveats_rosetta:, conflicts_with:, container:, depends_on:,
            deprecate_args:, desc:, disable_args:, homepage:, languages:, name:, no_autobump_message:, rename:,
            ruby_source_checksum:, ruby_source_path:, sha256:, supported_platforms:, tap:, url:, url_specs:, version:
          }

          if (variation = variations&.fetch(bottle_tag.to_sym, nil).presence)
            cask_args[:language_variations] = language_variations
            return generate_cask_struct_hash(**cask_args, **variation, bottle_tag:, ignore_types:)
          end

          language_structs = language_variations&.map do |language_variation|
            overrides = language_variation.except(:languages, :default, :value)
            [language_variation, generate_cask_struct_hash(**cask_args, **overrides, bottle_tag:, ignore_types:)]
          end

          conflicts_with_args = conflicts_with&.to_h
          container_args = container&.to_h do |key, value|
            next [key, value.to_sym] if key == :type

            [key, value]
          end
          depends_on_args = if depends_on
            process_depends_on(**depends_on.slice(*::Cask::DSL::DependsOn::VALID_KEYS))
          end

          if deprecate_args
            because = DeprecateDisable.to_reason_string_or_symbol(deprecate_args[:because]&.to_s, type: :cask)
            deprecate_args = deprecate_args.merge(because:)
          end

          if disable_args
            because = DeprecateDisable.to_reason_string_or_symbol(disable_args[:because]&.to_s, type: :cask)
            disable_args = disable_args.merge(because:)
          end

          sha256 = sha256.to_s
          sha256 = :no_check if sha256 == "no_check"

          cask_struct = CaskStruct.from_hash({
            "auto_updates"         => auto_updates,
            "caveats_rosetta"      => caveats_rosetta,
            "conflicts_with_args"  => conflicts_with_args,
            "container_args"       => container_args,
            "depends_on_args"      => depends_on_args,
            "deprecate_args"       => deprecate_args,
            "desc"                 => desc,
            "disable_args"         => disable_args,
            "homepage"             => homepage,
            "incompatible"         => supported_platforms&.map(&:to_sym)&.exclude?(bottle_tag.to_sym),
            "languages"            => languages,
            "names"                => name,
            "no_autobump_message"  => (Autobump.reason_from_api(no_autobump_message) if no_autobump_message),
            "raw_artifacts"        => (process_artifacts(artifacts) if artifacts),
            "raw_caveats"          => caveats,
            "renames"              => rename&.map { |operation| [operation[:from], operation[:to]] },
            "ruby_source_checksum" => { sha256: ruby_source_checksum&.fetch(:sha256, nil) }.compact,
            "ruby_source_path"     => ruby_source_path,
            "sha256"               => sha256,
            "tap_string"           => tap,
            "url_args"             => [url.to_s],
            "url_kwargs"           => (process_url_specs(**url_specs.slice(*::Cask::URL::SPEC_KEYS)) if url_specs),
            "version"              => version,

            # Should match CaskStruct::PREDICATES
            "auto_updates_present" => auto_updates.present?,
            "caveats_present"      => caveats.present?,
            "conflicts_present"    => conflicts_with_args.present?,
            "container_present"    => container.present?,
            "depends_on_present"   => depends_on_args.present?,
            "deprecate_present"    => deprecate_args.present?,
            "desc_present"         => desc.present?,
            "disable_present"      => disable_args.present?,
            "homepage_present"     => homepage.present?,
          }, ignore_types:)
          return cask_struct if language_structs.blank?

          serialised_cask = cask_struct.serialize
          processed_language_variations = language_structs.map do |variation, language_struct|
            language_data = language_struct.serialize.reject do |key, value|
              serialised_cask[key] == value
            end
            {
              languages: T.cast(variation[:languages], T::Array[String]),
              default:   variation[:default] == true,
              value:     T.cast(variation[:value], T.nilable(String)),
              overrides: language_data,
            }
          end

          CaskStruct.deserialize(serialised_cask.merge("language_variations" => processed_language_variations))
        end
      end
    end
  end
end
