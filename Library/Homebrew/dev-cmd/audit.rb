# typed: strict
# frozen_string_literal: true

require "api/env"
require "utils/profiling"

require "utils/text"

require "abstract_command"
require "formula"
require "utils/curl"
require "utils/github/actions"
require "utils/spdx"
require "extend/ENV"
require "formula_cellar_checks"
require "cmd/search"
require "style"
require "date"
require "missing_formula"
require "digest"
require "json"
require "formula_auditor"
require "tap_auditor"
require "utils/git"

module Homebrew
  module DevCmd
    class Audit < AbstractCommand
      cmd_args do
        description <<~EOS
          Check <formula> or <cask> for Homebrew coding style violations. This should be run
          before submitting a new formula or cask. If no <formula> or <cask> are provided, check
          all locally available formulae and casks and skip style checks. Will exit with a
          non-zero status if any errors are found.
        EOS
        flag   "--os=",
               description: "Audit the given operating system. (Pass `all` to audit all operating systems.)"
        flag   "--arch=",
               description: "Audit the given CPU architecture. (Pass `all` to audit all architectures.)"
        switch "--strict",
               description: "Run additional, stricter style checks."
        switch "--git",
               description: "Run additional, slower style checks that navigate the Git repository."
        switch "--online",
               description: "Run additional, slower style checks that require a network connection."
        switch "--installed",
               description: "Only check formulae and casks that are currently installed."
        switch "--eval-all",
               description: "Evaluate all available formulae and casks, whether installed or not, to audit them.",
               env:         :eval_all,
               replacement: "the default trusted-tap behaviour",
               odisabled:   true
        switch "--new",
               description: "Run various additional style checks to determine if a new formula or cask is eligible " \
                            "for Homebrew. This should be used when creating new formulae or casks and implies " \
                            "`--strict` and `--online`."
        switch "--[no-]signing",
               description: "Audit for app signatures, which are required by macOS on ARM.",
               odisabled:   true
        switch "--changed",
               description: "Check files that were changed from the `main` branch."
        flag   "--tap=",
               description: "Check formulae and casks within the given tap, specified as <user>`/`<repo>."
        switch "--fix",
               description: "Fix style violations automatically using RuboCop's auto-correct feature. " \
                            "When passed with `--online` for casks, also correct the `depends_on macos:` " \
                            "stanza and the case of artifact stanzas."
        switch "--display-cop-names",
               description: "Include the RuboCop cop name for each violation in the output. This is the default.",
               hidden:      true
        switch "--display-filename",
               description: "Prefix every line of output with the file or formula name being audited, to " \
                            "make output easy to grep."
        switch "--skip-style",
               description: "Skip running non-RuboCop style checks. Useful if you plan on running " \
                            "`brew style` separately. Enabled by default unless a formula is specified by name."
        switch "-D", "--audit-debug",
               description: "Enable debugging and profiling of audit methods."
        comma_array "--only",
                    description: "Specify a comma-separated <method> list to only run the methods named " \
                                 "`audit_`<method>."
        comma_array "--except",
                    description: "Specify a comma-separated <method> list to skip running the methods named " \
                                 "`audit_`<method>."
        comma_array "--only-cops",
                    description: "Specify a comma-separated <cops> list to check for violations of only the listed " \
                                 "RuboCop cops."
        comma_array "--except-cops",
                    description: "Specify a comma-separated <cops> list to skip checking for violations of the " \
                                 "listed RuboCop cops."
        switch "--formula", "--formulae",
               description: "Treat all named arguments as formulae."
        switch "--cask", "--casks",
               description: "Treat all named arguments as casks."

        conflicts "--installed", "--eval-all", "--changed", "--tap"
        conflicts "--only", "--except"
        conflicts "--only-cops", "--except-cops", "--strict"
        conflicts "--only-cops", "--except-cops", "--only"
        conflicts "--formula", "--cask"

        named_args [:formula, :cask], without_api: true
      end

      sig { params(total: Integer, corrected: Integer, sources: T::Hash[Symbol, Integer]).returns(String) }
      def format_problem_summary(total, corrected, sources)
        errors_summary = Utils.pluralize("problem", total, include_count: true)

        error_sources = sources.filter_map do |type, count|
          Utils.pluralize(type.to_s, count, include_count: true) unless count.zero?
        end

        errors_summary += " in #{Utils::Text.to_sentence(error_sources)}" if error_sources.any?

        errors_summary += " detected"

        if corrected.positive?
          corrected_problems = Utils.pluralize("problem", corrected, include_count: true)
          errors_summary += ", #{corrected_problems} corrected"
        end

        errors_summary
      end

      private

      sig {
        params(cask_audit_os: Symbol, cask_audit_arch: Symbol)
          .returns([T::Array[Formula], T::Array[Cask::Cask]])
      }
      def changed_packages(cask_audit_os, cask_audit_arch)
        tap = Tap.from_path(Dir.pwd)
        odie "`brew audit --changed` must be run inside a tap!" if tap.blank?

        audit_formulae = []
        audit_casks = []

        Utils::Git.changed_files(tap.path).each do |file|
          next unless file.end_with?(".rb")

          absolute_file = File.expand_path(file, tap.path)
          next unless File.exist?(absolute_file)

          if tap.formula_file?(file)
            audit_formulae << Formulary.from_tap_path(absolute_file)
          elsif tap.cask_file?(file) && (cask = cask_for_audit(absolute_file, cask_audit_os, cask_audit_arch))
            audit_casks << cask
          end
        end

        [audit_formulae, audit_casks]
      end
    end

    require_relative "audit/packages"
    require_relative "audit/targets"
    require_relative "audit/casks"
  end
end
