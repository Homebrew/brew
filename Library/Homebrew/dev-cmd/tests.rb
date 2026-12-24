# typed: strict
# frozen_string_literal: true

require "utils/browser"

require "abstract_command"
require "fileutils"
require "system_command"
require "test/support/helper/files"
require "utils/git"

module Homebrew
  module DevCmd
    class Tests < AbstractCommand
      include SystemCommand::Mixin

      cmd_args do
        description <<~EOS
          Run Homebrew's unit and integration tests.
        EOS
        switch "--coverage",
               description: "Generate code coverage reports."
        switch "--generic",
               description: "Run only OS-agnostic tests."
        switch "--online",
               description: "Include tests that use the GitHub API and tests that use any of the taps for " \
                            "official external commands."
        switch "--debug",
               description: "Enable debugging using `ruby/debug`, or surface the standard `odebug` output."
        switch "--changed",
               description: "Only runs tests on files that were changed from the `main` branch."
        switch "--fail-fast",
               description: "Exit early on the first failing test."
        switch "--load-only",
               description: "Load each test file independently without running its examples."
        switch "--no-parallel",
               description: "Run tests serially."
        switch "--stackprof",
               description: "Use `stackprof` to profile tests."
        switch "--vernier",
               description: "Use `vernier` to profile tests."
        switch "--ruby-prof",
               description: "Use `ruby-prof` to profile tests."
        flag   "--only=",
               description: "Run only `<test_script>_spec.rb`. Appending `:<line_number>` will start at a " \
                            "specific line."
        flag   "--shard=",
               description: "Run only `<index>` of `<total>` test shards."
        flag   "--profile=",
               description: "Output the <n> slowest tests. When run without `--no-parallel` this will output " \
                            "the slowest tests for each parallel test process."
        flag   "--seed=",
               description: "Randomise tests with the specified <value> instead of a random seed."

        conflicts "--changed", "--only", "--shard"
        conflicts "--stackprof", "--vernier", "--ruby-prof"

        named_args :none
      end

      sig { override.void }
      def run
        # Given we might be testing various commands, we probably want everything (except sorbet-static)
        groups = Utils::GemSetup.valid_gem_groups - ["sorbet"]
        groups << "prof" if args.stackprof? || args.vernier? || args.ruby_prof?
        Utils::GemSetup.install_bundler_gems!(groups:)
        require "parallel_tests/rspec/runner"

        HOMEBREW_LIBRARY_PATH.cd do
          # Read the user's Git configuration before setup_environment! changes HOME.
          files = changed_test_files if args.changed?
          setup_environment!

          # Needs required here, after `setup_environment!`, so that
          # `HOMEBREW_TEST_GENERIC_OS` is set and `OS.linux?` and `OS.mac?` both
          # `return false`.
          require "extend/os/dev-cmd/tests"

          check_test_environment!
          run_specs(files)
        end
      end
    end

    require_relative "tests/execution"
    require_relative "tests/environment"
    require_relative "tests/selection"
  end
end
