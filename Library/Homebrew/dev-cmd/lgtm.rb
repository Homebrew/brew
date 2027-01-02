# typed: strict
# frozen_string_literal: true

require "utils/brew_command"

require "diagnostic"
require "formula"
require "tap"

module Homebrew
  module DevCmd
    class Lgtm < AbstractCommand
      include SystemCommand::Mixin

      cmd_args do
        description <<~EOS
          Run `brew typecheck`, `brew style --changed` and the relevant `brew tests`,
          `brew audit` and `brew test` checks in one go.
        EOS
        switch "--online",
               description: "Run additional, slower checks that require a network connection."
        named_args :none
      end

      sig { override.void }
      def run
        Utils::GemSetup.install_bundler_gems!(groups: Utils::GemSetup.valid_gem_groups - ["sorbet"])

        tap = Tap.from_path(Dir.pwd)

        checks = Diagnostic::Checks.new
        git_origin = if tap.nil?
          checks.check_brew_git_origin
        elsif tap.core_tap?
          checks.examine_git_origin(tap.git_repository, Homebrew::EnvConfig.core_git_remote)
        elsif tap.official?
          checks.examine_git_origin(tap.git_repository, tap.default_remote)
        end
        opoo git_origin.to_s if git_origin

        typecheck_args = ["typecheck", tap&.name].compact
        ohai "brew #{typecheck_args.join(" ")}"
        Utils::BrewCommand.run!(*typecheck_args)
        puts

        ohai "brew style --changed --fix"
        Utils::BrewCommand.run! "style", "--changed", "--fix"
        puts

        if tap
          check_tap(tap)
        else
          audit_or_tests_args = ["--changed"]
          audit_or_tests_args << "--online" if args.online?
          ohai "brew tests #{audit_or_tests_args.join(" ")}"
          Utils::BrewCommand.run! "tests", *audit_or_tests_args
        end
      end

      private

      sig { params(tap: Tap).void }
      def check_tap(tap)
        package_file = ->(file) { tap.formula_file?(file) || tap.cask_file?(file) }
        # A format change adds and deletes the same package path with different extensions.
        additions_and_deletions = Utils.popen_read("git", "diff", "--name-only", "--no-relative",
                                                   "--diff-filter=AD", "main")
                                       .lines(chomp: true)
                                       .select(&package_file)
                                       .map { |file| Pathname(file).sub_ext("") }
                                       .tally
        changed_formulae = []
        new_formulae = []
        changed_casks = []
        new_casks = []
        changed_audit_args = ["--strict"]
        changed_audit_args << "--online" if args.online?
        new_audit_args = args.online? ? ["--new"] : ["--strict"]

        Utils.popen_read("git", "diff", "--name-only", "--no-relative", "--diff-filter=AMR", "main")
             .split("\n")
             .compact_blank
             .each do |file|
          package_path = Pathname(file).sub_ext("")
          tapped_name = "#{tap.name}/#{package_path.basename}"
          added = additions_and_deletions[package_path] == 1

          if tap.formula_file?(file)
            (added ? new_formulae : changed_formulae) << tapped_name
          elsif tap.cask_file?(file)
            (added ? new_casks : changed_casks) << tapped_name
          end
        end

        check_untracked_files(tap, new_formulae, new_casks)

        [
          [changed_audit_args, "--formula", changed_formulae],
          [new_audit_args, "--formula", new_formulae],
          [changed_audit_args, "--cask", changed_casks],
          [new_audit_args, "--cask", new_casks],
        ].each do |audit_args, type, names|
          next if names.empty?

          command = ["audit", *audit_args, "--skip-style", type, *names]
          ohai "brew #{command.join(" ")}"
          Utils::BrewCommand.run!(*command)
          puts
        end

        test_installed_formulae(changed_formulae + new_formulae)
      end

      sig { params(names: T::Array[String]).void }
      def test_installed_formulae(names)
        formulae_to_test = names.select do |formula_name|
          next true if Formulary.factory(formula_name).latest_version_installed?

          opoo "Skipping `brew test #{formula_name}`; the latest version is not installed."
          false
        end
        return if formulae_to_test.empty?

        ohai "brew test #{formulae_to_test.join(" ")}"
        Utils::BrewCommand.run! "test", *formulae_to_test
      end

      sig { params(tap: Tap, new_formulae: T::Array[String], new_casks: T::Array[String]).void }
      def check_untracked_files(tap, new_formulae, new_casks)
        if Utils.popen_read("git", "ls-files", "--others", "--exclude-standard", "--full-name")
                .split("\n")
                .any? { |file| tap.formula_file?(file) || tap.cask_file?(file) }
          opoo "Untracked formula or cask files are not checked by `brew lgtm`; stage or commit them first."
        end

        return if args.online? || [*new_formulae, *new_casks].blank?

        opoo "New formulae or casks were detected. Run `brew lgtm --online` to include `brew audit --new` checks."
      end
    end
  end
end
