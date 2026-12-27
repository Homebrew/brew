# typed: strict
# frozen_string_literal: true

module Homebrew
  module API
    module Cask
      module CaskStructGenerator
        module_function

        sig {
          params(
            arch:          T.nilable(T::Array[T::Hash[Symbol, T.any(String, Symbol, Integer)]]),
            cask:          T.nilable(T::Array[String]),
            formula:       T.nilable(T::Array[String]),
            linux:         T.nilable(T.any(LinuxRequirement, String)),
            macos:         T.nilable(T.any(MacOSRequirement, T::Hash[Symbol, T::Array[String]])),
            maximum_macos: T.nilable(T.any(MacOSRequirement, T::Hash[Symbol, T::Array[String]])),
          ).returns(CaskStruct::DependsOnArgs)
        }
        def process_depends_on(arch: nil, cask: nil, formula: nil, linux: nil, macos: nil, maximum_macos: nil)
          # Arch dependencies are encoded like `{ type: :intel, bits: 64 }`
          # but `depends_on arch:` only accepts `:intel` or `:arm64`
          arch_type = arch&.first&.fetch(:type)
          arch_name = if arch_type.to_s == "intel"
            :intel
          elsif arch_type
            :arm64
          end

          {
            arch:          arch_name,
            cask:,
            formula:,
            linux:         (:any if linux),
            macos:         (process_macos_requirement(macos) if macos),
            maximum_macos: (process_macos_requirement(maximum_macos) if maximum_macos),
          }.compact
        end

        sig {
          params(requirement: T.any(MacOSRequirement, T::Hash[Symbol, T::Array[String]]))
            .returns(T.nilable(T.any(String, Symbol, T::Array[Symbol])))
        }
        def process_macos_requirement(requirement)
          comparator, versions = requirement.to_h.first
          return :any if comparator.nil? || versions.nil?

          if comparator.to_sym == :==
            return versions.filter_map { |version| MacOSVersion::SYMBOLS.key(version) }.presence
          end

          version = versions.first
          return :any if version.blank?

          version_symbol = MacOSVersion::SYMBOLS.key(version)
          return version_symbol if version_symbol.nil? || [:>=, :<=].include?(comparator.to_sym)

          "#{comparator} :#{version_symbol}"
        end

        sig { params(artifacts: T::Array[::Cask::Cask::ArtifactEntry]).returns(T::Array[CaskStruct::ArtifactArgs]) }
        def process_artifacts(artifacts)
          artifacts.filter_map do |artifact|
            key, args = artifact.find { |artifact_key, _| artifact_key != :target }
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
            next [key, [], {}, Homebrew::API::CaskStruct::EMPTY_BLOCK] if args.nil?

            # Only `target` is published as a string.
            args = [args] if args.is_a?(String)
            kwargs = case (last_arg = args.last)
            when Hash
              # Language variations share these arrays, so do not modify them.
              args = args.first(args.size - 1)
              last_arg
            else
              {}
            end
            [key, args, kwargs, nil]
          end
        end

        sig {
          params(
            using:      T.nilable(T.any(String, Symbol)),
            tag:        T.nilable(String),
            branch:     T.nilable(String),
            revisions:  T.nilable(T::Hash[Symbol, String]),
            revision:   T.nilable(String),
            trust_cert: T.nilable(T::Boolean),
            cookies:    T.nilable(T::Hash[Symbol, String]),
            referer:    T.nilable(String),
            headers:    T.nilable(T::Array[String]),
            user_agent: T.nilable(String),
            data:       T.nilable(T::Hash[Symbol, String]),
            only_path:  T.nilable(String),
          ).returns(T::Hash[Symbol, T.anything])
        }
        def process_url_specs(using: nil, tag: nil, branch: nil, revisions: nil, revision: nil, trust_cert: nil,
                              cookies: nil, referer: nil, headers: nil, user_agent: nil, data: nil, only_path: nil)
          {
            using:      using&.to_sym,
            tag:,
            branch:,
            revisions:,
            revision:,
            trust_cert:,
            cookies:,
            referer:,
            # `Cask::URL` takes `header` but publishes it as `headers`.
            header:     headers,
            user_agent: (Utils.convert_to_string_or_symbol(user_agent) if user_agent),
            data:,
            only_path:,
          }.compact_blank
        end
      end
    end
  end
end
