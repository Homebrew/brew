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
require "test_bot/test_runner/tests"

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

        if full_run?(args) || args.only_formulae?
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
                                                skip_setup:,
                                                skip_cleanup_before:,
                                                skip_cleanup_after:,
                                                args:)
          skip_setup = true
          skip_cleanup_before = true
          tests += current_tests.values.compact
          run_tests(current_tests, args:)
        end

        failed_steps = tests.map(&:failed_steps)
                            .flatten
                            .compact
        ignored_steps = tests.map(&:ignored_steps)
                             .flatten
                             .compact
        steps_output = if failed_steps.blank? && ignored_steps.blank?
          "All steps passed!"
        else
          output_lines = []

          if ignored_steps.present?
            ignored_count = Utils.pluralize("failed step", ignored_steps.count, include_count: true)
            output_lines << "Warning: #{ignored_count} ignored!"
            output_lines += ignored_steps.map(&:command_trimmed)
          end

          if failed_steps.present?
            failed_count = Utils.pluralize("failed step", failed_steps.count, include_count: true)
            output_lines << "Error: #{failed_count}!"
            output_lines += failed_steps.map(&:command_trimmed)
          end

          output_lines.join("\n")
        end
        puts steps_output

        steps_output_path = Pathname.new("steps_output.txt")
        steps_output_path.unlink if steps_output_path.exist?
        steps_output_path.write(steps_output)

        if args.junit? && (full_run?(args) || args.only_casks? ||
                           args.only_formulae? || args.only_formulae_dependents?)
          junit_filters = %w[audit test]
          junit = Junit.new(tests)
          junit.build(filters: junit_filters)
          junit.write("brew-test-bot.xml")
        end

        failed_steps.empty?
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
    end
  end
end
