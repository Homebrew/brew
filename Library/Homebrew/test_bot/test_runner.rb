# typed: strict
# frozen_string_literal: true

require "test_bot/junit"
require "test_bot/test"
require "test_bot/test_cleanup"
require "test_bot/test_formulae"
require "test_bot/cleanup_after"
require "test_bot/cleanup_before"
require "test_bot/packages_detect"
require "test_bot/casks"
require "test_bot/formulae_dependents"
require "test_bot/bottles_fetch"
require "test_bot/formulae"
require "test_bot/setup"
require "test_bot/tap_syntax"

module Homebrew
  module TestBot
    module TestRunner
      TestRunnerTypes = T.type_alias do
        {
          setup:               T.nilable(Setup),
          tap_syntax:          T.nilable(TapSyntax),
          detect:              T.nilable(PackagesDetect),
          casks:               T.nilable(Casks),
          formulae:            T.nilable(Formulae),
          formulae_dependents: T.nilable(FormulaeDependents),
          cleanup_before:      T.nilable(CleanupBefore),
          cleanup_after:       T.nilable(CleanupAfter),
          bottles_fetch:       T.nilable(BottlesFetch),
        }
      end

      sig { params(tap: T.nilable(Tap), git: String, args: Homebrew::Cmd::TestBotCmd::Args).returns(T::Boolean) }
      def self.run!(tap, git:, args:)
        tests = T.let([], T::Array[Test])
        skip_setup = args.skip_setup?
        skip_cleanup_before = T.let(false, T::Boolean)

        bottle_output_path = Pathname.new("bottle_output.txt")
        linkage_output_path = Pathname.new("linkage_output.txt")
        skipped_or_failed_formulae_output_path = Pathname.new("skipped_or_failed_formulae-#{Utils::Bottles.tag}.txt")
        @skipped_or_failed_formulae_output_path = T.let(skipped_or_failed_formulae_output_path,
                                                        T.nilable(Pathname))

        full_run = full_run?(args)
        test_formulae = full_run || args.only_formulae?
        test_casks = full_run || args.only_casks?
        if test_formulae
          ensure_blank_file_exists!(bottle_output_path)
          ensure_blank_file_exists!(linkage_output_path)
          ensure_blank_file_exists!(skipped_or_failed_formulae_output_path)
        end

        output_paths = {
          bottle:                     bottle_output_path,
          linkage:                    linkage_output_path,
          skipped_or_failed_formulae: skipped_or_failed_formulae_output_path,
        }

        test_bot_args = args.named.dup

        # With no arguments just build the most recent commit.
        test_bot_args << "HEAD" if test_bot_args.empty?

        test_bot_args.each do |argument|
          skip_cleanup_after = argument != test_bot_args.last
          current_tests = build_tests(argument, tap:,
                                                git:,
                                                output_paths:,
                                                test_formulae:,
                                                test_casks:,
                                                skip_setup:,
                                                skip_cleanup_before:,
                                                skip_cleanup_after:,
                                                args:)
          skip_setup = true
          skip_cleanup_before = true
          tests += current_tests.values.compact
          run_tests(current_tests, args:)
        end

        failed_steps = report_steps(tests)

        if args.junit? && (test_formulae || test_casks || args.only_formulae_dependents?)
          junit_filters = %w[audit test]
          junit = Junit.new(tests)
          junit.build(filters: junit_filters)
          junit.write("brew-test-bot.xml")
        end

        failed_steps.empty?
      end

      sig { params(tests: T::Array[Homebrew::TestBot::Test]).returns(T::Array[Homebrew::TestBot::Step]) }
      private_class_method def self.report_steps(tests)
        failed_steps = tests.flat_map(&:failed_steps).compact
        ignored_steps = tests.flat_map(&:ignored_steps).compact
        output_lines = []
        if ignored_steps.present?
          ignored_count = Utils.pluralize("failed step", ignored_steps.count, include_count: true)
          output_lines << "Warning: #{ignored_count} ignored"
          output_lines += ignored_steps.map(&:command_trimmed)
        end
        if failed_steps.present?
          failed_count = Utils.pluralize("failed step", failed_steps.count, include_count: true)
          output_lines << "Error: #{failed_count}!"
          output_lines += failed_steps.map(&:command_trimmed)
        end
        steps_output = output_lines.empty? ? "All steps passed." : output_lines.join("\n")
        puts steps_output

        steps_output_path = Pathname.new("steps_output.txt")
        steps_output_path.unlink if steps_output_path.exist?
        steps_output_path.write(steps_output)

        failed_steps
      end

      # Whether the caller selected the default set of phases.
      sig { params(args: Homebrew::Cmd::TestBotCmd::Args).returns(T::Boolean) }
      def self.full_run?(args)
        [args.only_cleanup_before?, args.only_setup?, args.only_tap_syntax?, args.only_packages_detect?,
         args.only_formulae?, args.only_casks?, args.only_formulae_dependents?,
         args.only_bottles_fetch?, args.only_cleanup_after?].none?
      end

      sig { params(file: Pathname).void }
      def self.ensure_blank_file_exists!(file)
        if file.exist?
          file.truncate(0)
        else
          FileUtils.touch(file)
        end
      end
      private_class_method :ensure_blank_file_exists!

      sig {
        params(
          argument:            String,
          tap:                 T.nilable(Tap),
          git:                 String,
          output_paths:        T::Hash[Symbol, Pathname],
          test_formulae:       T::Boolean,
          test_casks:          T::Boolean,
          skip_setup:          T::Boolean,
          skip_cleanup_before: T::Boolean,
          skip_cleanup_after:  T::Boolean,
          args:                Homebrew::Cmd::TestBotCmd::Args,
        ).returns(TestRunnerTypes)
      }
      def self.build_tests(argument, tap:, git:, output_paths:, test_formulae:, test_casks:, skip_setup:,
                           skip_cleanup_before:, skip_cleanup_after:, args:)
        full_run = full_run?(args)

        options = { dry_run: args.dry_run?, fail_fast: args.fail_fast?, verbose: args.verbose? }
        setup = Setup.new(**options) if !skip_setup && (full_run || args.only_setup?)
        if full_run || args.only_tap_syntax?
          tap_syntax = TapSyntax.new(tap: tap || CoreTap.instance, git:, **options)
        end

        if detect_packages?(args, test_formulae:, test_casks:)
          detect = PackagesDetect.new(argument, tap:, git:, **options)
        end
        casks = Casks.new(tap:, **options) if test_casks
        formulae = Formulae.new(tap:, git:, output_paths:, **options) if test_formulae
        if test_dependents?(args, test_formulae:)
          formulae_dependents = FormulaeDependents.new(tap:, git:, **options)
        end

        cleanup_before, cleanup_after = cleanup_tests(tap, git, options, args, skip_cleanup_before:,
                                                       skip_cleanup_after:)

        bottles_fetch = BottlesFetch.new(tap:, git:, **options) if args.only_bottles_fetch?

        { setup:, tap_syntax:, detect:, casks:, formulae:, formulae_dependents:,
          cleanup_before:, cleanup_after:, bottles_fetch: }
      end
      private_class_method :build_tests

      sig {
        params(tap: T.nilable(Tap), git: String, options: T::Hash[Symbol, T::Boolean],
               args: Homebrew::Cmd::TestBotCmd::Args, skip_cleanup_before: T::Boolean,
               skip_cleanup_after: T::Boolean)
          .returns([T.nilable(CleanupBefore), T.nilable(CleanupAfter)])
      }
      private_class_method def self.cleanup_tests(tap, git, options, args, skip_cleanup_before:, skip_cleanup_after:)
        full_run = full_run?(args)
        if Homebrew::TestBot.cleanup?(args)
          if !skip_cleanup_before && (full_run || args.only_cleanup_before?)
            cleanup_before = CleanupBefore.new(tap:, git:, **options)
          end
          if !skip_cleanup_after && (full_run || args.only_cleanup_after?)
            cleanup_after = CleanupAfter.new(tap:, git:, **options)
          end
        end
        [cleanup_before, cleanup_after]
      end

      sig { params(args: Homebrew::Cmd::TestBotCmd::Args, test_formulae: T::Boolean).returns(T::Boolean) }
      private_class_method def self.test_dependents?(args, test_formulae:)
        !args.skip_dependents? && (test_formulae || args.only_formulae_dependents?)
      end

      sig {
        params(args: Homebrew::Cmd::TestBotCmd::Args, test_formulae: T::Boolean, test_casks: T::Boolean)
          .returns(T::Boolean)
      }
      def self.detect_packages?(args, test_formulae:, test_casks:)
        return true if args.only_packages_detect?
        return false if !test_formulae && !test_casks

        [args.testing_casks, args.testing_formulae, args.added_formulae,
         args.deleted_formulae].all?(&:nil?)
      end
      private_class_method :detect_packages?

      sig { params(tests: TestRunnerTypes, args: Homebrew::Cmd::TestBotCmd::Args).void }
      def self.run_tests(tests, args:)
        tests[:cleanup_before]&.run!(args:)
        begin
          run_setup_tests(tests, args)

          detect = tests[:detect]
          detect&.run!(args:)
          packages = detect || args
          tests[:casks]&.run!(packages.testing_casks.to_a,
                              added_casks: detect&.added_casks.to_a | args.added_casks.to_a, args:)

          testing_formulae = packages.testing_formulae.to_a
          added_formulae = packages.added_formulae.to_a
          deleted_formulae = packages.deleted_formulae.to_a
          return if (detect || tests[:casks]) && testing_formulae.empty? && deleted_formulae.empty?

          skipped_or_failed_formulae = if (formulae_test = tests[:formulae])
            formulae_test.testing_formulae = testing_formulae
            formulae_test.added_formulae = added_formulae
            formulae_test.deleted_formulae = deleted_formulae

            formulae_test.run!(args:)

            formulae_test.skipped_or_failed_formulae
          else
            skipped_or_failed_formulae_from_input(args)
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

      sig { params(tests: TestRunnerTypes, args: Homebrew::Cmd::TestBotCmd::Args).void }
      private_class_method def self.run_setup_tests(tests, args)
        tests[:setup]&.run!(args:)
        tests[:tap_syntax]&.run!(args:)
      end

      sig { params(args: Homebrew::Cmd::TestBotCmd::Args).returns(T::Array[String]) }
      private_class_method def self.skipped_or_failed_formulae_from_input(args)
        names = args.skipped_or_failed_formulae.presence
        return Array.new(names) if names

        path = @skipped_or_failed_formulae_output_path
        return [] unless path&.exist?

        path.read.chomp.split(",")
      end
    end
  end
end
