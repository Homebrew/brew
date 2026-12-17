# typed: strict
# frozen_string_literal: true

module Homebrew
  module TestBot
    module TestRunner
      sig {
        params(
          argument:            String,
          tap:                 T.nilable(Tap),
          git:                 String,
          output_paths:        T::Hash[Symbol, Pathname],
          skip_setup:          T::Boolean,
          skip_cleanup_before: T::Boolean,
          skip_cleanup_after:  T::Boolean,
          args:                Homebrew::Cmd::TestBotCmd::Args,
        ).returns(TestRunnerTypes)
      }
      def self.build_tests(argument, tap:, git:, output_paths:, skip_setup:,
                           skip_cleanup_before:, skip_cleanup_after:, args:)
        full_run = full_run?(args)
        test_formulae = full_run || args.only_formulae?
        test_casks = full_run || args.only_casks?

        options = { dry_run: args.dry_run?, fail_fast: args.fail_fast?, verbose: args.verbose? }
        setup = Setup.new(**options) if !skip_setup && (full_run || args.only_setup?)
        if full_run || args.only_tap_syntax?
          tap_syntax = TapSyntax.new(tap: tap || CoreTap.instance, git:, **options)
        end

        detect_packages = (test_formulae || test_casks) &&
                          [args.testing_casks, args.testing_formulae, args.added_formulae,
                           args.deleted_formulae].all?(&:nil?)
        if args.only_packages_detect? || detect_packages
          detect = PackagesDetect.new(argument, tap:, git:, **options)
        end
        casks = Casks.new(tap:, **options) if test_casks
        formulae = Formulae.new(tap:, git:, output_paths:, **options) if test_formulae
        if !args.skip_dependents? && (test_formulae || args.only_formulae_dependents?)
          formulae_dependents = FormulaeDependents.new(tap:, git:, **options)
        end

        if Homebrew::TestBot.cleanup?(args)
          if !skip_cleanup_before && (full_run || args.only_cleanup_before?)
            cleanup_before = CleanupBefore.new(tap:, git:, **options)
          end
          if !skip_cleanup_after && (full_run || args.only_cleanup_after?)
            cleanup_after = CleanupAfter.new(tap:, git:, **options)
          end
        end

        bottles_fetch = BottlesFetch.new(tap:, git:, **options) if args.only_bottles_fetch?

        { setup:, tap_syntax:, detect:, casks:, formulae:, formulae_dependents:,
          cleanup_before:, cleanup_after:, bottles_fetch: }
      end
      private_class_method :build_tests

      sig { params(tests: TestRunnerTypes, args: Homebrew::Cmd::TestBotCmd::Args).void }
      def self.run_tests(tests, args:)
        tests[:cleanup_before]&.run!(args:)
        begin
          tests[:setup]&.run!(args:)
          tests[:tap_syntax]&.run!(args:)

          detect = tests[:detect]
          detect&.run!(args:)
          tests[:casks]&.run!(detect&.testing_casks || args.testing_casks.to_a,
                              added_casks: detect&.added_casks.to_a | args.added_casks.to_a, args:)

          testing_formulae = detect&.testing_formulae || args.testing_formulae.to_a
          added_formulae = detect&.added_formulae || args.added_formulae.to_a
          deleted_formulae = detect&.deleted_formulae || args.deleted_formulae.to_a
          return if (detect || tests[:casks]) && testing_formulae.empty? && deleted_formulae.empty?

          skipped_or_failed_formulae = if (formulae_test = tests[:formulae])
            formulae_test.testing_formulae = testing_formulae
            formulae_test.added_formulae = added_formulae
            formulae_test.deleted_formulae = deleted_formulae

            formulae_test.run!(args:)

            formulae_test.skipped_or_failed_formulae
          elsif (skipped_or_failed_formulae_args = args.skipped_or_failed_formulae.presence)
            Array.new(skipped_or_failed_formulae_args)
          elsif (output_path = @skipped_or_failed_formulae_output_path)&.exist?
            output_path.read.chomp.split(",")
          else
            []
          end

          if (dependents_test = tests[:formulae_dependents])
            dependents_test.testing_formulae = testing_formulae
            dependents_test.skipped_or_failed_formulae = skipped_or_failed_formulae
            dependents_test.tested_formulae = args.tested_formulae.to_a.presence || testing_formulae

            dependents_test.run!(args:)
          end

          if (fetch_test = tests[:bottles_fetch])
            fetch_test.testing_formulae = testing_formulae

            fetch_test.run!(args:)
          end
        ensure
          tests[:cleanup_after]&.run!(args:)
        end
      end
      private_class_method :run_tests
    end
  end
end
