# typed: strict
# frozen_string_literal: true

module Homebrew
  module API
    module Formula
      module FormulaStructGenerator
        module_function

        # `:codesign` and custom requirement classes are not supported.
        API_SUPPORTED_REQUIREMENTS = [:arch, :linux, :macos, :maximum_macos, :xcode].freeze
        private_constant :API_SUPPORTED_REQUIREMENTS

        RequirementsArray = T.type_alias do
          T::Array[T::Hash[String, T.untyped]]
        end

        sig { params(requirements_array: RequirementsArray, spec: Symbol).returns(T::Array[FormulaStruct::DependsOnArgs]) }
        def process_requirements(requirements_array, spec)
          requirements_array.filter_map do |req|
            # API generators pass `Formula#to_hash` directly, without converting symbols and versions to strings.
            next unless req["specs"].map(&:to_sym).include?(spec)

            req_name = req["name"].to_sym
            next if API_SUPPORTED_REQUIREMENTS.exclude?(req_name)

            req_version = case req_name
            when :arch
              req["version"]&.to_sym
            when :macos, :maximum_macos
              MacOSVersion::SYMBOLS.key(req["version"].to_s)
            else
              req["version"]
            end

            req_tags = []
            req_tags << req_version if req_version.present?
            req_tags += req.fetch("contexts", []).map do |tag|
              case tag
              when String
                tag.to_sym
              when Hash
                tag.deep_transform_keys(&:to_sym)
              else
                tag
              end
            end

            if req_tags.empty?
              req_name
            else
              { req_name => req_tags }
            end
          end
        end
      end
    end
  end
end
