# typed: strict
# frozen_string_literal: true

require "abstract_command"
require "test_bot"
require "utils/bottles"

module Homebrew
  module Cmd
    class TestBotCmd < AbstractCommand
      cmd_args do
        usage_banner <<~EOS
          `test-bot` [<options>] [<formula>|<cask>]

          Tests the full lifecycle of a Homebrew change to a tap (Git repository). For example, for a GitHub Actions pull request that changes a formula `brew test-bot` will ensure the system is cleaned and set up to test the formula, install the formula, run various tests and checks on it, bottle (package) the binaries and test formulae that depend on it to ensure they aren't broken by these changes.

          For cask changes, it fetches and audits the cask, then tests installation and uninstallation on supported platforms.

          Only supports GitHub Actions as a CI provider. This is because Homebrew uses GitHub Actions and it's freely available for public and private use with macOS and Linux workers.
        EOS

        {
          "--dry-run"                      => "Print what would be done rather than doing it.",
          "--cleanup"                      => "Clean all state from the Homebrew directory. Use with care.",
          "--skip-setup"                   => "Don't check if the local system is set up correctly.",
          "--build-from-source"            => "Build from source rather than building bottles.",
          "--build-dependents-from-source" => "Build a limited set of dependents from source in addition to " \
                                              "testing bottles. " \
                                              "Up to 10 per formula per shard, prioritising popular " \
                                              "dependents in a sharded group.",
          "--junit"                        => "generate a JUnit XML test results file.",
          "--keep-old"                     => "Run `brew bottle --keep-old` to build new bottles for a single " \
                                              "platform.",
          "--skip-relocation"              => "Run `brew bottle --skip-relocation` to build new bottles that " \
                                              "don't require relocation.",
          "--only-json-tab"                => "Run `brew bottle --only-json-tab` to build new bottles that do not " \
                                              "contain a tab.",
          "--local"                        => "Ask Homebrew to write verbose logs under `./logs/` and set `$HOME` " \
                                              "to `./home/`",
        }.each { |name, description| switch name, description: }
        flag   "--tap=",
               description: "Use the given tap. Defaults to the current tap, or the core tap for syntax checking."
        switch "--fail-fast",
               description: "Immediately exit on a failing step."
        switch "-v", "--verbose",
               description: "Print test step output in real time. Has the side effect of " \
                            "passing output as raw bytes instead of re-encoding in UTF-8."
        switch "--test-default-formula",
               description: "Use a default testing formula when not building " \
                            "a tap and no other formulae are specified."
        flag   "--root-url=",
               description: "Use the specified <URL> as the root of the bottle's URL instead of Homebrew's default."
        flag   "--git-name=",
               description: "Set the Git author/committer names to the given name."
        flag   "--git-email=",
               description: "Set the Git author/committer email to the given email."
        {
          "--publish"            => "Publish the uploaded bottles.",
          "--skip-online-checks" => "Skip online audit checks and livecheck, including for new packages.",
          "--skip-new"           => "Don't pass `--new` to `brew audit` for new packages.",
        }.each { |name, description| switch name, description: }
        switch "--skip-new-strict",
               depends_on:  "--skip-new",
               description: "Don't pass `--strict` to `brew audit` for new packages."
        switch "--skip-dependents",
               description: "Don't test any dependents."
        switch "--skip-livecheck",
               description: "Skip livecheck for formulae and casks."
        switch "--[no-]skip-recursive-dependents",
               description: "Only test the direct dependents (default: enabled).",
               replacement: "the default behaviour",
               odisabled:   true
        {
          "--skip-checksum-only-audit"  => "Don't audit checksum-only changes.",
          "--skip-stable-version-audit" => "Don't audit the stable version.",
          "--skip-revision-audit"       => "Don't audit the revision.",
        }.each { |name, description| switch name, description: }
        comma_array "--except=",
                    description: "Skip the listed `brew audit` methods for formulae and casks."
        {
          "--only-cleanup-before" => "Only run the pre-cleanup step. Needs `--cleanup`, except in GitHub Actions.",
          "--only-setup"          => "Only run the local system setup check step.",
          "--only-tap-syntax"     => "Only run the tap syntax check step.",
        }.each { |name, description| switch name, description: }
        switch "--stable",
               depends_on:  "--only-tap-syntax",
               description: "Only run the tap syntax checks needed on stable brew."
        switch "--only-casks",
               description: "Only fetch, audit and test changed or named casks."
        switch "--skip-install",
               depends_on:  "--only-casks",
               description: "With `--only-casks`, fetch and audit casks without installing them."
        switch "--only-formulae",
               description: "Only run the formulae steps."
        switch "--only-packages-detect", "--only-formulae-detect",
               description: "Only detect added, modified and deleted formulae and casks."
        switch "--only-formulae-dependents",
               description: "Only run the formulae dependents steps."
        switch "--only-bottles-fetch",
               description: "Only run the bottles fetch steps. This optional post-upload test checks that all " \
                            "the bottles were uploaded correctly. It is not run unless requested and only needs " \
                            "to be run on a single machine. The bottle commit to be tested must be on the tested " \
                            "branch."
        switch "--only-cleanup-after",
               description: "Only run the post-cleanup step. Needs `--cleanup`, except in GitHub Actions."
        {
          "--testing-formulae="           => "Use these testing formulae rather than running package detection.",
          "--added-formulae="             => "Use these added formulae rather than running package detection.",
          "--deleted-formulae="           => "Use these deleted formulae rather than running package detection.",
          "--testing-casks="              => "Use these testing casks rather than running package detection.",
          "--added-casks="                => "Treat these testing casks as newly added.",
          "--skipped-or-failed-formulae=" => "Use these skipped or failed formulae from formulae steps for a " \
                                             "formulae dependents step.",
          "--tested-formulae="            => "Use these tested formulae from formulae steps for a formulae " \
                                             "dependents step.",
        }.each { |name, description| comma_array name, description: }
        switch "--print-padded-prefix",
               description: "Print the padded bottle prefix for the current platform.",
               hidden:      true
        flag   "--formulae-dependents-shard=",
               description: "Only test the formulae dependents in the given <SHARD/TOTAL>.",
               hidden:      true
        conflicts "--only-packages-detect", "--testing-formulae"
        conflicts "--only-packages-detect", "--added-formulae"
        conflicts "--only-packages-detect", "--deleted-formulae"
        conflicts "--only-packages-detect", "--testing-casks"
        conflicts "--only-packages-detect", "--added-casks"
        conflicts "--only-packages-detect", "--only-bottles-fetch"
        conflicts "--only-casks", "--only-bottles-fetch"
        conflicts "--skip-dependents", "--only-formulae-dependents"
        conflicts "--only-cleanup-before", "--only-setup", "--only-tap-syntax",
                  "--only-casks", "--only-formulae", "--only-packages-detect",
                  "--only-formulae-dependents", "--only-cleanup-after", "--skip-setup"
      end

      sig { override.void }
      def run
        if args.print_padded_prefix?
          tag = Utils::Bottles.tag
          padded_prefix = tag.padded_prefix
          odie "No padded bottle prefix is available for #{tag}." if padded_prefix.nil?

          puts padded_prefix
          return
        end

        if GitHub::Actions.env_set?
          ENV["HOMEBREW_COLOR"] = "1"
          ENV["HOMEBREW_GITHUB_ACTIONS"] = "1"
        end
        ENV["HOMEBREW_TEST_BOT"] = "1"

        if args.only_formulae? || TestBot::TestRunner.full_run?(args)
          Utils::GemSetup.install_bundler_gems!(groups: ["ast"])
        end

        TestBot.run!(args)
      end
    end
  end
end
