# typed: strict
# frozen_string_literal: true

module Homebrew
  module TestBot
    class FormulaeDependents
      private

      sig {
        params(
          dependent:           Formula,
          testable_dependents: T::Array[Formula],
          args:                Homebrew::Cmd::TestBotCmd::Args,
          build_from_source:   T::Boolean,
        ).void
      }
      def install_dependent(dependent, testable_dependents, args:, build_from_source: false)
        return if skip_dependent?(dependent)

        cleanup_during!(@dependent_testing_formulae, args:)

        required_dependent_deps = dependent.deps.reject(&:optional?)
        bottled_on_current_version = bottled?(dependent, no_older_versions: true)
        ignore_dependent_failures = !args.test_default_formula? && !bottled_on_current_version
        dependent_was_previously_installed = dependent.latest_version_installed?

        testable = testable_dependents.include?(dependent)
        dependent_dependencies = dependencies_for_dependent(dependent, testable:)

        unless dependent_was_previously_installed
          fetch_formulae = dependent_dependencies.reject(&:satisfied?).map(&:name)
          return unless fetch_dependent?(dependent, fetch_formulae,
                                         testable:, build_from_source:)

          build_args = build_from_source ? ["--build-from-source"] : []

          unlink_conflicts dependent

          test "brew", "install", *build_args, "--only-dependencies",
               named_args:      dependent.full_name,
               ignore_failures: !bottled_on_current_version,
               env:             { "HOMEBREW_DEVELOPER" => nil }

          env = build_from_source ? git_dependency_env(required_dependent_deps, testing: false) : {}
          test "brew", "install", *build_args,
               named_args:      dependent.full_name,
               env:             env.merge({ "HOMEBREW_DEVELOPER" => nil }),
               ignore_failures: ignore_dependent_failures
          return unless steps.fetch(-1).passed?
        end
        return unless dependent.latest_version_installed?

        linkage_passed = check_dependent_linkage?(dependent, ignore_dependent_failures:, build_from_source:, args:)

        test_passed = true
        if testable
          test "brew", "install", "--only-dependencies", "--include-test", dependent.full_name

          link_test_dependencies(dependent_dependencies)

          test "brew", "test", "--retry", "--verbose",
               named_args:      dependent.full_name,
               env:             git_dependency_env(required_dependent_deps, testing: true),
               ignore_failures: ignore_dependent_failures
          test_passed = steps.fetch(-1).passed?
        end

        test "brew", "uninstall", "--force", "--ignore-dependencies", dependent.full_name

        return if !linkage_passed || !test_passed

        record_tested_dependent(dependent, build_from_source:, bottled_on_current_version:,
                                dependent_was_previously_installed:)
      end

      sig {
        params(dependent: Formula, build_from_source: T::Boolean, bottled_on_current_version: T::Boolean,
               dependent_was_previously_installed: T::Boolean)
          .void
      }
      def record_tested_dependent(dependent, build_from_source:, bottled_on_current_version:,
                                  dependent_was_previously_installed:)
        @tested_dependents_list&.write("#{dependent.full_name}\n", mode: "a")
        return unless build_from_source
        return if bottled_on_current_version || dependent_was_previously_installed

        suggest_bottling_dependent(dependent)
      end

      sig {
        params(dependent: Formula, ignore_dependent_failures: T::Boolean, build_from_source: T::Boolean,
               args: Homebrew::Cmd::TestBotCmd::Args).returns(T::Boolean)
      }
      def check_dependent_linkage?(dependent, ignore_dependent_failures:, build_from_source:, args:)
        if !dependent.keg_only? && !dependent.linked_keg.exist?
          unlink_conflicts dependent
          test "brew", "link", dependent.full_name
        end
        test "brew", "install", "--only-dependencies", dependent.full_name
        test "brew", "linkage", "--test",
             named_args:      dependent.full_name,
             ignore_failures: ignore_dependent_failures
        linkage_passed = steps.fetch(-1).passed?

        if linkage_passed && !build_from_source
          # Check for opportunistic linkage. Ignore failures because
          # they can be unavoidable but we still want to know about them.
          test "brew", "linkage", "--test", "--strict",
               named_args:      dependent.full_name,
               ignore_failures: !args.test_default_formula?
        end

        linkage_passed
      end

      sig { params(dependencies: T::Array[Dependency]).void }
      def link_test_dependencies(dependencies)
        dependencies.each do |dependency|
          dependency_f = dependency.to_formula
          next if dependency_f.keg_only?
          next if dependency_f.linked?

          unlink_conflicts dependency_f
          test "brew", "link", dependency_f.full_name
        end
      end

      sig { params(dependent: Formula).void }
      def suggest_bottling_dependent(dependent)
        return unless GitHub::Actions.env_set?
        return unless dependent.deps.all? { |d| bottled?(d.to_formula, no_older_versions: true) }

        puts GitHub::Actions::Annotation.new(
          :notice,
          "All tests passed.",
          file:  dependent.path.to_s.delete_prefix("#{repository}/"),
          title: "#{dependent} should be bottled for #{Homebrew::TestBot.runner_os_title}",
        )
      end

      sig { params(dependent: Formula, testable: T::Boolean).returns(T::Array[Dependency]) }
      def dependencies_for_dependent(dependent, testable:)
        Dependency.expand(
          dependent,
          cache_key: "test-bot-dependent-dependencies-#{dependent.full_name}",
        ) do |dep_dependent, dependency|
          next if !dependency.build? && !dependency.test? && !dependency.optional?
          next if dependency.test? &&
                  dep_dependent == dependent &&
                  !dependency.optional? &&
                  testable

          Dependable::PRUNE
        end
      end

      sig { params(dependent: Formula).returns(T::Boolean) }
      def skip_dependent?(dependent)
        if @skip_candidates&.include?(dependent.full_name) &&
           artifact_cache_valid?(dependent, formulae_dependents: true)
          @tested_dependents_list&.write("#{dependent.full_name}\n", mode: "a")
          skipped dependent.name, "#{dependent.full_name} has been tested at #{previous_github_sha}"
          return true
        end

        if (messages = unsatisfied_requirements_messages(dependent))
          skipped dependent.name, messages
          return true
        end

        if dependent.deprecated? || dependent.disabled?
          verb = dependent.disabled? ? :disabled : :deprecated
          skipped dependent.name, "#{dependent.full_name} has been #{verb}."
          return true
        end
        false
      end
    end
  end
end
