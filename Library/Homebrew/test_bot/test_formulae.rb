# typed: strict
# frozen_string_literal: true

require "package_manager_cache"
require "trust"

module Homebrew
  module TestBot
    class TestFormulae < Test
      sig { returns(T::Array[String]) }
      attr_accessor :skipped_or_failed_formulae

      sig { returns(Pathname) }
      attr_reader :artifact_cache

      sig { returns(T::Hash[String, T::Array[String]]) }
      attr_reader :downloaded_artifacts

      sig {
        params(
          tap:       T.nilable(Tap),
          git:       T.nilable(String),
          dry_run:   T::Boolean,
          fail_fast: T::Boolean,
          verbose:   T::Boolean,
        ).void
      }
      def initialize(tap:, git:, dry_run:, fail_fast:, verbose:)
        super

        @skipped_or_failed_formulae = T.let([], T::Array[String])
        @artifact_cache = T.let(Pathname.new("artifact-cache"), Pathname)
        # Let's keep track of the artifacts we've already downloaded
        # to avoid repeatedly trying to download the same thing.
        downloaded_artifacts = Hash.new { |h, k| h[k] = [] }
        @downloaded_artifacts = T.let(downloaded_artifacts, T::Hash[String, T::Array[String]])
        @installed_formulae_deps = T.let(nil, T.nilable(T::Hash[String, T::Array[String]]))
        @testing_formulae = T.let([], T::Array[String])
        @tested_formulae = T.let([], T::Array[String])
      end

      protected

      # Let the formula use its Git dependency during the phases that require it.
      sig { params(deps: T::Array[Dependency], testing: T::Boolean).returns(T::Hash[String, NilClass]) }
      def git_dependency_env(deps, testing:)
        needs_git = deps.any? do |dep|
          next false if dep.name != "git"

          if testing
            !dep.build? || dep.test?
          else
            !dep.test? || dep.build?
          end
        end
        needs_git ? { "HOMEBREW_GIT_PATH" => nil } : {}
      end

      sig { params(formula: Formula).returns(T.nilable(String)) }
      def unsatisfied_requirements_messages(formula)
        f = Formulary.factory(formula.full_name)
        fi = FormulaInstaller.new(f, build_bottle: true)

        unsatisfied_requirements, = fi.expand_requirements
        return if unsatisfied_requirements.blank?

        unsatisfied_requirements.values.flatten.map(&:message).join("\n").presence
      end

      sig { returns(T::Array[String]) }
      def sorted_formulae
        changed_formulae_dependents = {}

        @testing_formulae.each do |formula|
          formula_dependencies =
            Utils.popen_read("brew", "deps", "--full-name",
                             "--include-build",
                             "--include-test", formula)
                 .split("\n")
          # deps can fail if deps are not tapped
          unless $CHILD_STATUS.success?
            Formulary.factory(formula).recursive_dependencies
            # If we haven't got a TapFormulaUnavailableError, then something else is broken
            raise "Failed to determine dependencies for '#{formula}'."
          end

          unchanged_dependencies = formula_dependencies - @testing_formulae
          changed_dependencies = formula_dependencies - unchanged_dependencies
          changed_dependencies.each do |changed_formula|
            changed_formulae_dependents[changed_formula] ||= 0
            changed_formulae_dependents[changed_formula] += 1
          end
        end

        changed_formulae = changed_formulae_dependents.sort do |a1, a2|
          a2[1].to_i <=> a1[1].to_i
        end
        changed_formulae.map!(&:first)
        unchanged_formulae = @testing_formulae - changed_formulae
        changed_formulae + unchanged_formulae
      end
    end

    require_relative "test_formulae/artifacts"
    require_relative "test_formulae/history"
    require_relative "test_formulae/bottles"
    require_relative "test_formulae/setup"
  end
end
