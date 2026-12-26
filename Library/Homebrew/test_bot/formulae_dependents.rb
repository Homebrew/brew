# typed: strict
# frozen_string_literal: true

require "test_runner_formula"

module Homebrew
  module TestBot
    class FormulaeDependents < TestFormulae
      MAX_DEPENDENTS_FROM_SOURCE = 10
      private_constant :MAX_DEPENDENTS_FROM_SOURCE

      DependentWithDependencies = T.type_alias { [Formula, T::Array[Dependency]] }
      private_constant :DependentWithDependencies

      sig { params(testing_formulae: T::Array[String]).returns(T::Array[String]) }
      attr_writer :testing_formulae

      sig { params(tested_formulae: T::Array[String]).returns(T::Array[String]) }
      attr_writer :tested_formulae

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
        @formula_install_ranks = T.let(nil, T.nilable(T::Hash[String, Integer]))

        super
        @testing_formulae_with_tested_dependents = T.let([], T::Array[String])
        @tested_dependents_list = T.let(nil, T.nilable(Pathname))
        @dependent_testing_formulae = T.let([], T::Array[String])
        @tested_dependents = T.let([], T::Array[String])
        @formulae_dependents_filter = T.let(nil, T.nilable(T::Array[String]))
        @dependent_pairs_by_formula = T.let({}, T::Hash[String, T::Array[DependentWithDependencies]])
      end

      sig { params(args: Homebrew::Cmd::TestBotCmd::Args).void }
      def run!(args:)
        if args.formulae_dependents_shard.present? && !args.only_formulae_dependents?
          raise UsageError, "`--formulae-dependents-shard` requires `--only-formulae-dependents`."
        end

        test "brew", "untap", "--force", "homebrew/cask" if !tap&.core_cask_tap? && CoreCaskTap.instance.installed?

        installable_bottles = @tested_formulae - @skipped_or_failed_formulae
        unneeded_formulae = @tested_formulae - @testing_formulae
        @skipped_or_failed_formulae += unneeded_formulae

        info_header "Skipped or failed formulae:"
        puts skipped_or_failed_formulae

        @testing_formulae_with_tested_dependents = []
        @tested_dependents_list = Pathname("tested-dependents-#{Utils::Bottles.tag}.txt")

        @dependent_testing_formulae = sorted_formulae - skipped_or_failed_formulae

        install_formulae_if_needed_from_bottles!(installable_bottles, args:)

        download_artifacts_from_previous_run!("dependents{,_#{previous_run_artifact_specifier}*}",
                                              dry_run: args.dry_run?)
        skip_candidates = if (tested_dependents_cache = artifact_cache/@tested_dependents_list).exist?
          tested_dependents_cache.read.split("\n")
        else
          []
        end
        @skip_candidates = T.let(skip_candidates, T.nilable(T::Array[String]))

        if args.formulae_dependents_shard.present?
          dependent_pairs = @dependent_testing_formulae.flat_map do |formula_name|
            dependent_pairs_for_formula(formula_name, args:)
          end
          dependent_pairs.uniq! { |dependent, _| dependent.full_name }

          @formulae_dependents_filter = dependents_for_shard(dependent_pairs, args.formulae_dependents_shard.to_s)
                                        .map { |dependent, _| dependent.full_name }
        end

        @dependent_testing_formulae.each do |formula_name|
          cleanup_package_manager_caches
          dependent_formulae!(formula_name, args:)
          puts
        end

        return unless GitHub::Actions.env_set?

        # Remove `bash` after it is tested, since leaving a broken `bash`
        # installation in the environment can cause issues with subsequent
        # GitHub Actions steps.
        return unless @dependent_testing_formulae.include?("bash")

        test "brew", "uninstall", "--formula", "--force", "bash"
      end

      private

      sig { params(installable_bottles: T::Array[String], args: Homebrew::Cmd::TestBotCmd::Args).void }
      def install_formulae_if_needed_from_bottles!(installable_bottles, args:)
        installable_bottles.each do |formula_name|
          formula = Formulary.factory(formula_name)
          next if formula.latest_version_installed?
          next unless TestRunnerFormula.new(formula).compatible_with_tag?(Utils::Bottles.tag)

          install_formula_from_bottle!(formula_name, testing_formulae_dependents: true, dry_run: args.dry_run?)
        rescue FormulaUnavailableError, TapFormulaAmbiguityError => e
          opoo e
        end
      end

      sig { params(_dependent: Formula).returns(T::Boolean) }
      def build_dependent_from_source?(_dependent)
        true
      end

      sig { params(formula: Formula).void }
      def unlink_conflicts(formula)
        return if formula.keg_only?
        return if formula.linked_keg.exist?

        conflicts = formula.conflicts.map { |c| Formulary.factory(c.name) }.select(&:any_version_installed?)
        formula_recursive_dependencies = formula.recursive_dependencies
        formula_recursive_dependencies.each do |dependency|
          conflicts += dependency.to_formula.conflicts.map do |c|
            Formulary.factory(c.name)
          end.select(&:any_version_installed?)
        end
        conflicts.each do |conflict|
          test "brew", "unlink", conflict.name
        end
      end
    end

    require_relative "formulae_dependents/sharding"
    require_relative "formulae_dependents/dependents"
    require_relative "formulae_dependents/installation"
    require_relative "formulae_dependents/fetch"
  end
end
