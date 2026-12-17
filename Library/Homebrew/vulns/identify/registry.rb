# typed: strict
# frozen_string_literal: true

module Homebrew
  module Vulns
    module Identify
      sig { params(url: T.nilable(String)).returns(T.nilable(RegistryPackage)) }
      def self.registry_package(url)
        return if url.nil?

        result = registry_purl(url)
        return if result.nil?

        ecosystem, purl = result
        registry_package_from_purl(ecosystem, purl)
      end

      # Build a canonical registry package from reviewed OSV package fields.
      # Returns nil for unsupported ecosystems or non-canonical package names.
      sig {
        params(ecosystem: String, name: String, version: T.nilable(String)).returns(T.nilable(RegistryPackage))
      }
      def self.registry_package_for(ecosystem:, name:, version: nil)
        return unless REGISTRY_PURL_TYPES.key?(ecosystem)
        return if name.empty? || name.match?(/\s/)

        namespace = T.let(nil, T.nilable(String))
        purl_name = T.let(name, String)
        case ecosystem
        when "npm"
          if name.start_with?("@")
            namespace, separator, purl_name = name.partition("/")
            return if namespace == "@" || separator.empty? || purl_name.empty? || purl_name.include?("/")
          elsif name.include?("/")
            return
          end
        when "Maven"
          namespace, separator, purl_name = name.rpartition(":")
          return if separator.empty? || namespace.empty? || purl_name.empty? || namespace.include?(":")
        end

        package = registry_package_from_purl(ecosystem, purl_for(ecosystem, namespace:, name: purl_name, version:))
        package if package.name == name
      end

      sig { params(ecosystem: String, purl: Purl).returns(RegistryPackage) }
      def self.registry_package_from_purl(ecosystem, purl)
        name = case purl.type
        when "maven" then "#{purl.namespace}:#{purl.name}"
        # OSV keys PyPI packages by their PEP 503 normalised name.
        when "pypi" then purl.name.gsub(/[-_.]+/, "-")
        # CPANSA is keyed on the distribution name alone, without the author.
        when "cpan" then purl.name
        else purl.namespace ? "#{purl.namespace}/#{purl.name}" : purl.name
        end
        RegistryPackage.new(ecosystem:, name:, version: purl.version, purl: purl.to_s).freeze
      end
      private_class_method :registry_package_from_purl

      sig {
        params(ecosystem: String, name: String, namespace: T.nilable(String),
               version: T.nilable(String)).returns(Purl)
      }
      def self.purl_for(ecosystem, name:, namespace: nil, version: nil)
        Purl.new(type: REGISTRY_PURL_TYPES.fetch(ecosystem), namespace:, name:, version:)
      end
      private_class_method :purl_for
    end
  end
end
