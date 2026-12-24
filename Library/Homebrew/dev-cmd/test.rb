# typed: strict
# frozen_string_literal: true

require "abstract_command"
require "download_queue"
require "extend/ENV"
require "sandbox"
require "timeout"

module Homebrew
  module DevCmd
    class Test < AbstractCommand
      cmd_args do
        description <<~EOS
          Run the test method provided by an installed formula.
          There is no standard output or return code, but generally it should notify the
          user if something is wrong with the installed formula.

          *Example:* `brew install jruby && brew test jruby`
        EOS
        switch "-f", "--force",
               description: "Test formulae even if they are unlinked."
        switch "--HEAD",
               description: "Test the HEAD version of a formula."
        switch "--keep-tmp",
               description: "Retain the temporary files created for the test."
        switch "--retry",
               description: "Retry if a testing fails."

        named_args :installed_formula, min: 1, without_api: CoreTap.instance.installed?
      end

      sig { override.void }
      def run
        Utils::GemSetup.install_bundler_gems!(groups: ["formula_test"], setup_path: false)

        require "formula_assertions"
        require "formula_free_port"
        require "utils/fork"

        args.named.to_resolved_formulae.each { |formula| test_formula(formula) }
      end

      private

      sig { params(formula: Formula).returns(T::Boolean) }
      def retry_test?(formula)
        @test_failed ||= T.let(Set.new, T.nilable(T::Set[T.untyped]))
        if args.retry? && @test_failed.add?(formula)
          oh1 "Testing #{formula.full_name} (again)"
          formula.clear_cache
          ENV["RUST_BACKTRACE"] = "full"
          true
        else
          Homebrew.failed = true
          false
        end
      end
    end

    require_relative "test/formula"
  end
end
