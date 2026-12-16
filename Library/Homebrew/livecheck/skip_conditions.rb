# typed: strict
# frozen_string_literal: true

require "livecheck/skip_conditions/cask"
require "livecheck/skip_conditions/formula"
require "livecheck/skip_conditions/reporting"

module Homebrew
  module Livecheck
    # The `Livecheck::SkipConditions` module primarily contains methods that
    # check for various formula/cask/resource conditions where a check should be skipped.
    module SkipConditions
      sig {
        params(
          package_or_resource: T.any(Formula, Cask::Cask, Resource),
          livecheck_defined:   T::Boolean,
          full_name:           T::Boolean,
          verbose:             T::Boolean,
        ).returns(T::Hash[Symbol, T.untyped])
      }
      private_class_method def self.package_or_resource_skip(
        package_or_resource,
        livecheck_defined,
        full_name: false,
        verbose: false
      )
        formula = package_or_resource if package_or_resource.is_a?(Formula)

        if (stable_url = formula&.stable&.url)
          stable_is_gist = stable_url.match?(%r{https?://gist\.github(?:usercontent)?\.com/}i)
          stable_from_google_code_archive = stable_url.match?(
            %r{https?://storage\.googleapis\.com/google-code-archive-downloads/}i,
          )
          stable_from_internet_archive = stable_url.match?(%r{https?://web\.archive\.org/}i)
        end

        skip_message = if package_or_resource.livecheck.skip_msg.present?
          package_or_resource.livecheck.skip_msg
        elsif !livecheck_defined
          if stable_from_google_code_archive
            "Stable URL is from Google Code Archive"
          elsif stable_from_internet_archive
            "Stable URL is from Internet Archive"
          elsif stable_is_gist
            "Stable URL is a GitHub Gist"
          end
        end

        return {} if !package_or_resource.livecheck.skip? && skip_message.blank?

        skip_messages = [skip_message] if skip_message
        Livecheck.status_hash(package_or_resource, "skipped", skip_messages, full_name:, verbose:)
      end

      # Skip conditions for formulae.
      FORMULA_CHECKS = [
        :package_or_resource_skip,
        :formula_head_only,
        :formula_disabled,
        :formula_deprecated,
        :formula_versioned,
      ].freeze
      private_constant :FORMULA_CHECKS

      # Skip conditions for casks.
      CASK_CHECKS = [
        :package_or_resource_skip,
        :cask_disabled,
        :cask_deprecated,
        :cask_extract_plist,
        :cask_version_latest,
        :cask_url_unversioned,
      ].freeze
      private_constant :CASK_CHECKS

      # Skip conditions for resources.
      RESOURCE_CHECKS = [
        :package_or_resource_skip,
      ].freeze
      private_constant :RESOURCE_CHECKS

      # If a formula/cask/resource should be skipped, we return a hash from
      # `Livecheck#status_hash`, which contains a `status` type and sometimes
      # error `messages`.
      sig {
        params(
          package_or_resource: T.any(Formula, Cask::Cask, Resource),
          full_name:           T::Boolean,
          verbose:             T::Boolean,
          extract_plist:       T::Boolean,
        ).returns(T::Hash[Symbol, T.untyped])
      }
      def self.skip_information(package_or_resource, full_name: false, verbose: false, extract_plist: true)
        livecheck_defined = package_or_resource.livecheck_defined?

        checks = case package_or_resource
        when Formula
          FORMULA_CHECKS
        when Cask::Cask
          CASK_CHECKS
        when Resource
          RESOURCE_CHECKS
        end

        checks.each do |method_name|
          skip_hash = case method_name
          when :cask_extract_plist
            send(method_name, package_or_resource, livecheck_defined, full_name:, verbose:, extract_plist:)
          else
            send(method_name, package_or_resource, livecheck_defined, full_name:, verbose:)
          end
          return skip_hash if skip_hash.present?
        end

        {}
      end
    end
  end
end
