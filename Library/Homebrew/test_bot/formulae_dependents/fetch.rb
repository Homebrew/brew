# typed: strict
# frozen_string_literal: true

module Homebrew
  module TestBot
    class FormulaeDependents
      private

      sig {
        params(
          dependent: Formula, fetch_formulae: T::Array[String], testable: T::Boolean, build_from_source: T::Boolean,
        ).returns(T::Boolean)
      }
      def fetch_dependent?(dependent, fetch_formulae, testable:, build_from_source:)
        build_args = []
        fetch_args = ["--retry"]
        fetch_args << "--test" if testable

        if build_from_source
          required_dependent_deps = dependent.deps.reject(&:optional?)
          required_dependent_reqs = dependent.requirements.reject(&:optional?)
          install_curl_if_needed(dependent)
          install_mercurial_if_needed(required_dependent_deps, required_dependent_reqs)
          install_subversion_if_needed(required_dependent_deps, required_dependent_reqs)

          build_args << "--build-from-source"
        end

        if build_from_source || testable
          test "brew", "fetch", *build_args, *fetch_args, dependent.full_name
          return false if steps.fetch(-1).failed?
        else
          fetch_formulae << dependent.full_name
        end

        if fetch_formulae.present?
          test "brew", "fetch", "--retry", *fetch_formulae
          return false if steps.fetch(-1).failed?
        end

        true
      end
    end
  end
end
