# typed: strict
# frozen_string_literal: true

require "livecheck/packages/references"
require "livecheck/packages/urls"

module Homebrew
  module Livecheck
    # Package names, references and URLs used by livecheck.
    module Packages
      extend T::Helpers

      requires_ancestor { T.class_of(Livecheck) }

      sig {
        params(packages: T::Array[T.any(Formula, Cask::Cask)], full_name: T::Boolean)
          .returns(T::Array[T.any(Formula, Cask::Cask)])
      }
      def ambiguous_packages(packages, full_name: false)
        packages.group_by { |item| package_or_resource_name(item, full_name:) }
                .values
                .select { |items| items.length > 1 }
                .flatten
      end
      private :ambiguous_packages

      sig { params(package_or_resource: T.any(Formula, Cask::Cask, Resource)).returns(T.nilable(Version)) }
      def current_version(package_or_resource)
        case package_or_resource
        when Formula
          if package_or_resource.head_only?
            commit = package_or_resource.any_installed_version&.version&.commit
            Version.new(commit) if commit
          else
            package_or_resource.stable&.version
          end
        when Cask::Cask
          package_or_resource.version&.then { Version.new(it) }
        when Resource
          package_or_resource.version
        else
          T.absurd(package_or_resource)
        end
      end

      sig { params(package_or_resource: T.any(Formula, Cask::Cask, Resource), full_name: T::Boolean).returns(String) }
      def package_or_resource_name(package_or_resource, full_name: false)
        case package_or_resource
        when Formula
          formula_name(package_or_resource, full_name:)
        when Cask::Cask
          cask_name(package_or_resource, full_name:)
        when Resource
          package_or_resource.name.to_s
        else
          T.absurd(package_or_resource)
        end
      end

      private

      # Returns the fully-qualified name of a cask if the `full_name` argument is
      # provided; returns the name otherwise.
      sig { params(cask: Cask::Cask, full_name: T::Boolean).returns(String) }
      def cask_name(cask, full_name: false)
        full_name ? cask.full_name : cask.token
      end

      # Returns the fully-qualified name of a formula if the `full_name` argument is
      # provided; returns the name otherwise.
      sig { params(formula: Formula, full_name: T::Boolean).returns(String) }
      def formula_name(formula, full_name: false)
        full_name ? formula.full_name : formula.name
      end
    end
  end
end
