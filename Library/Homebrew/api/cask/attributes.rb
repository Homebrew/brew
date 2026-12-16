# typed: strict
# frozen_string_literal: true

module Homebrew
  module API
    module Cask
      module CaskStructGenerator
        module_function

        sig { params(depends_on: T::Hash[Symbol, T.untyped]).returns(CaskStruct::DependsOnArgs) }
        def process_depends_on(depends_on)
          depends_on.to_h do |key, value|
            # Arch dependencies are encoded like `{ type: :intel, bits: 64 }`
            # but `depends_on arch:` only accepts `:intel` or `:arm64`
            if key == :arch
              next [:arch, :intel] if value.first[:type].to_sym == :intel

              next [:arch, :arm64]
            end
            next [key, :any] if key == :linux

            next [key, value] unless [:macos, :maximum_macos].include?(key)

            value = value.to_h if value.is_a?(MacOSRequirement)
            dep_type = value.keys.first
            next [key, :any] unless dep_type

            if dep_type.to_sym == :==
              version_symbols = value[dep_type].filter_map do |version|
                MacOSVersion::SYMBOLS.key(version)
              end
              next [key, version_symbols.presence]
            end

            version_symbol = value[dep_type].first
            next [key, :any] if version_symbol.blank?

            version_symbol = MacOSVersion::SYMBOLS.key(version_symbol)
            next [key, version_symbol] if [:>=, :<=].include?(dep_type.to_sym) && version_symbol

            version_dep = "#{dep_type} :#{version_symbol}" if version_symbol
            [key, version_dep]
          end.compact
        end

        sig { params(artifacts: T::Array[T::Hash[Symbol, T.untyped]]).returns(T::Array[CaskStruct::ArtifactArgs]) }
        def process_artifacts(artifacts)
          artifacts.filter_map do |artifact|
            key = artifact.keys.find { |artifact_key| artifact_key != :target }
            if key.nil?
              odebug "Ignoring cask artifact without a stanza key: #{artifact.keys.inspect}"
              next
            end
            unless ::Cask::DSL::ARTIFACT_DSL_METHODS.include?(key)
              odebug "Ignoring unsupported cask artifact stanza: #{key}"
              next
            end

            # Pass an empty block to artifacts like postflight that can't be loaded from the API,
            # but need to be set to something.
            next [key, [], {}, Homebrew::API::CaskStruct::EMPTY_BLOCK] if artifact[key].nil?

            args = artifact[key]
            kwargs = if args.last.is_a?(Hash)
              args.pop
            else
              {}
            end
            [key, args, kwargs, nil]
          end
        end

        sig { params(url_specs: T::Hash[Symbol, T.untyped]).returns(T::Hash[Symbol, T.anything]) }
        def process_url_specs(url_specs)
          url_specs.except(*::Cask::URL::DEPRECATED_URL_SPECS).to_h do |key, value|
            value = case key
            when :user_agent
              Utils.convert_to_string_or_symbol(value)
            when :using
              value.to_sym
            else
              value
            end

            [key, value]
          end.compact_blank
        end
      end
    end
  end
end
