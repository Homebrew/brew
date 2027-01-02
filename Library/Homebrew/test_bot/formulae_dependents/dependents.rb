# typed: strict
# frozen_string_literal: true

module Homebrew
  module TestBot
    class FormulaeDependents
      private

      sig { params(formula_name: String, args: Homebrew::Cmd::TestBotCmd::Args).void }
      def dependent_formulae!(formula_name, args:)
        cleanup_during!(@dependent_testing_formulae, args:)

        test_header(:FormulaeDependents, method: "dependent_formulae!(#{formula_name})")
        @testing_formulae_with_tested_dependents << formula_name

        formula = Formulary.factory(formula_name)

        info_header "Determining dependents..."

        dependents = untested_dependents(formula_name, args:)

        # Split into dependents that we could potentially be building from source and those
        # we should not. The criteria is that a dependent must have bottled dependencies and
        # the `--build-dependents-from-source` flag was passed. Total source build dependents
        # are limited per formula per shard to avoid overly long CI runtime.
        source_dependents = []
        if args.build_dependents_from_source?
          source_dependents, dependents = split_source_dependents(dependents)
        end

        # From the non-source list, get rid of any dependents we are only a build dependency to
        filter_test_dependents(formula, dependents)

        dependents = dependents.transpose.first.to_a
        source_dependents = source_dependents.transpose.first.to_a

        bottled_dependents = dependents.select { |dep| bottled?(dep) }
        all_dependents = source_dependents + bottled_dependents
        testable_dependents = all_dependents.select(&:test_defined?)

        info_header "Source dependents:"
        puts source_dependents

        info_header "Bottled dependents:"
        puts bottled_dependents

        info_header "Testable dependents:"
        puts testable_dependents

        return if all_dependents.empty?

        # If we installed this from a bottle, then the formula isn't linked.
        # If the formula isn't linked, `brew install --only-dependences` does
        # nothing with the message:
        #     Warning: formula x.y.z is already installed, it's just not linked.
        #     To link this version, run:
        #       brew link formula
        unlink_conflicts formula
        test "brew", "link", formula_name unless formula.keg_only?

        # Install formula dependencies. These may not be installed.
        test "brew", "install", "--only-dependencies",
             named_args:      formula_name,
             ignore_failures: !bottled?(formula, no_older_versions: true),
             env:             { "HOMEBREW_DEVELOPER" => nil }
        return unless steps.fetch(-1).passed?

        # Restore etc/var files that may have been nuked in the build stage.
        test "brew", "postinstall",
             named_args:      formula_name,
             ignore_failures: !bottled?(formula, no_older_versions: true)
        return unless steps.fetch(-1).passed?

        # Test texlive first to avoid GitHub-hosted runners running out of storage.
        # TODO: Try generalising this by sorting dependents according to install size,
        #       where ideally install size should include recursive dependencies.
        [source_dependents, bottled_dependents].each do |dependent_array|
          texlive = dependent_array.find { |dependent| dependent.name == "texlive" }
          next if texlive.blank?

          dependent_array.delete(texlive)
          dependent_array.unshift(texlive)
        end

        source_dependents.each do |dependent|
          install_dependent(dependent, testable_dependents, build_from_source: true, args:)
          install_dependent(dependent, testable_dependents, args:) if bottled?(dependent)
        end

        bottled_dependents.each do |dependent|
          install_dependent(dependent, testable_dependents, args:)
        end

        @tested_dependents |= (source_dependents + bottled_dependents).map(&:full_name)
      end

      sig { params(formula: Formula, dependents: T::Array[[Formula, T::Array[Dependency]]]).void }
      def filter_test_dependents(formula, dependents)
        dependents.select! do |_, deps|
          deps.reject { |d| d.build? && !d.test? }
              .map(&:to_formula)
              .include?(formula)
        end
      end

      sig {
        params(formula_name: String, args: Homebrew::Cmd::TestBotCmd::Args).returns(T::Array[DependentWithDependencies])
      }
      def untested_dependents(formula_name, args:)
        dependents = dependent_pairs_for_formula(formula_name, args:)
        if (filter = @formulae_dependents_filter)
          dependents = dependents.select do |dependent, _|
            filter.include?(dependent.name) || filter.include?(dependent.full_name)
          end
        end
        dependents.reject! { |dependent, _| @tested_dependents.include?(dependent.full_name) }
        dependents
      end

      sig {
        params(formula_name: String, args: Homebrew::Cmd::TestBotCmd::Args)
          .returns(T::Array[DependentWithDependencies])
      }
      def dependent_pairs_for_formula(formula_name, args:)
        @dependent_pairs_by_formula[formula_name] ||= begin
          uses_args = %w[--formula]
          uses_include_test_args = [*uses_args, "--include-test"]
          uses_env = { "HOMEBREW_STDERR" => "1" }
          dependents = with_env(uses_env) do
            Utils.safe_popen_read("brew", "uses", *uses_include_test_args, formula_name)
                 .split("\n")
          end

          # TODO: Consider handling the following case better.
          #       `foo` has a build dependency on `bar`, and `bar` has a runtime dependency on
          #       `baz`. When testing `baz` with `--build-dependents-from-source`, `foo` is
          #       not tested, but maybe should be.
          dependents += with_env(uses_env) do
            Utils.safe_popen_read("brew", "uses", *uses_args, "--include-build", formula_name)
                 .split("\n")
          end
          dependents.uniq!
          dependents.sort!

          dependents -= @tested_formulae
          dependents = dependents.map do |d|
            f = Formulary.factory(d)
            [f, f.deps.reject { |dependency| dependency.implicit? || dependency.optional? }]
          end

          # Defer formulae which could be tested later
          # i.e. formulae that also depend on something else yet to be built in this test run.
          unless args.only_formulae_dependents?
            dependents.reject! do |_, deps|
              still_to_test = @dependent_testing_formulae - @testing_formulae_with_tested_dependents
              deps.map { |d| d.to_formula.full_name }.intersect?(still_to_test)
            end
          end

          dependents
        end
      end
    end
  end
end
