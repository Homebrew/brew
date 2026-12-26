# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class Bump
      private

      sig {
        params(
          formula:                Formula,
          formula_latest_version: String,
        ).returns(T::Array[ResourceVersionInfo])
      }
      def collect_resource_versions(formula, formula_latest_version)
        resource_versions = []

        formula.resources.each do |resource|
          next unless resource.livecheck_defined?
          next if resource.livecheck.skip?

          # Resources that reference :parent track the formula version directly
          if resource.livecheck.formula == :parent
            current = resource.version.to_s
            resource_versions << ResourceVersionInfo.new(
              name:                resource.name,
              current_version:     current,
              latest_version:      formula_latest_version,
              outdated:            Version.new(current) < Version.new(formula_latest_version),
              newer_than_upstream: Version.new(current) > Version.new(formula_latest_version),
            )
            next
          end

          resource_info = Livecheck.resource_version(
            resource,
            formula_latest_version,
            json:      true,
            full_name: false,
            debug:     false,
            quiet:     true,
            verbose:   false,
          )

          if resource_info.empty? || resource_info[:status] == "error"
            resource_versions << ResourceVersionInfo.new(
              name:                resource.name,
              current_version:     resource.version.to_s,
              latest_version:      nil,
              outdated:            false,
              newer_than_upstream: false,
              error:               resource_info[:messages]&.map(&:strip)&.join("\n"),
            )
            next
          end

          version_info = resource_info[:version]
          next if version_info.blank?

          resource_versions << ResourceVersionInfo.new(
            name:                resource.name,
            current_version:     version_info[:current],
            latest_version:      version_info[:latest],
            outdated:            version_info[:outdated] == true,
            newer_than_upstream: version_info[:newer_than_upstream] == true,
          )
        end

        resource_versions
      end
    end
  end
end
