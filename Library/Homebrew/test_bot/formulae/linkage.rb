# typed: strict
# frozen_string_literal: true

module Homebrew
  module TestBot
    class Formulae
      private

      sig {
        params(
          formula: Formula, formula_name: String, deps: T::Array[Dependency],
          args: Homebrew::Cmd::TestBotCmd::Args, ignore_failures: T::Boolean
        ).void
      }
      def test_linkage_and_formula(formula, formula_name, deps, args:, ignore_failures:)
        test("brew", "linkage", "--test", named_args: formula_name, ignore_failures:, report_analytics: true)
        failed_linkage_or_test_messages = []
        failed_linkage_or_test_messages << "linkage failed" unless steps.fetch(-1).passed?

        if steps.fetch(-1).passed?
          # Check for opportunistic linkage. Ignore failures because
          # they can be unavoidable but we still want to know about them.
          test "brew", "linkage", "--cached", "--test", "--strict",
               named_args:      formula_name,
               ignore_failures: !args.test_default_formula?
        end

        test "brew", "linkage", "--cached", formula_name
        @linkage_output_path.write(Formatter.headline(steps.fetch(-1).command_trimmed, color: :blue), mode: "a")
        @linkage_output_path.write("\n", mode: "a")
        @linkage_output_path.write(steps.fetch(-1).output, mode: "a")

        test "brew", "install", "--formula", "--only-dependencies", "--include-test", formula_name

        if formula.test_defined?
          env = {}
          env["HOMEBREW_GIT_PATH"] = nil if deps.any? do |d|
            d.name == "git" && (!d.build? || d.test?)
          end

          # Intentionally not passing --retry here to avoid papering over
          # flaky tests when a formula isn't being pulled in as a dependent.
          test(
            "brew", "test", "--verbose", named_args: formula_name, env:, ignore_failures:, report_analytics: true
          )
          failed_linkage_or_test_messages << "test failed" unless steps.fetch(-1).passed?
        end

        # Move bottle and don't test dependents if the formula linkage or test failed.
        return if failed_linkage_or_test_messages.blank?

        if @bottle_filename && @bottle_json_filename
          relocate_bottle_artifacts([@bottle_filename, @bottle_json_filename], @bottle_filename.dirname/"failed")
        end

        failed(formula_name, failed_linkage_or_test_messages.join(", "), ignore_failures:)
      end
    end
  end
end
