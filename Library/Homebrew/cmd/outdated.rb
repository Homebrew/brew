# typed: strict
# frozen_string_literal: true

require "abstract_command"
require "formula"
require "cask/caskroom"
require "api"
require "minimum_version"

module Homebrew
  module Cmd
    class Outdated < AbstractCommand
      cmd_args do
        description <<~EOS
          List installed casks and formulae that have an updated version available. By default, version
          information is displayed in interactive shells and suppressed otherwise.
        EOS
        switch "-q", "--quiet",
               description: "List only the names of outdated kegs (takes precedence over `--verbose`)."
        switch "-v", "--verbose",
               description: "Include detailed version information."
        switch "--formula", "--formulae",
               description: "List only outdated formulae."
        switch "--cask", "--casks",
               description: "List only outdated casks."
        flag   "--json",
               description: "Print outdated formulae and casks in JSON format. " \
                            "The default and only supported version is `v2`."
        flag   "--minimum-version=", "--min-version=",
               description: "Only list a named formula or cask with an installed version below the given " \
                            "minimum version."
        switch "--vulnerable",
               description: "Only list outdated formulae with open vulnerabilities from OSV.dev. " \
                            "Stop if any candidate cannot be reliably scanned. Implies `--formula`."
        flag   "--severity=",
               depends_on:  "--vulnerable",
               description: "Only select findings at or above `low`, `medium`, `high` or `critical`."
        switch "--fetch-HEAD",
               description: "Fetch the upstream repository to detect if the HEAD installation of the " \
                            "formula is outdated. Otherwise, the repository's HEAD will only be checked for " \
                            "updates when a new stable or development version has been released."
        switch "-g", "--greedy",
               description: "Also include outdated casks with `version :latest` and `auto_updates true` " \
                            "casks that would otherwise be skipped.",
               env:         :upgrade_greedy
        switch "--greedy-latest",
               description: "Also include outdated casks including those with `version :latest`."
        switch "--greedy-auto-updates",
               description: "Also include outdated `auto_updates true` casks that would otherwise be skipped."

        conflicts "--quiet", "--verbose", "--json"
        conflicts "--formula", "--cask"
        conflicts "--vulnerable", "--cask"

        named_args [:formula, :cask]
      end

      sig { override.void }
      def run
        raise UsageError, "`--minimum-version` requires exactly one formula or cask argument." if
          minimum_version.present? && args.named.length != 1

        case json_version(args.json)
        when :v1
          odie "`brew outdated --json=v1` is no longer supported. Use brew outdated --json=v2 instead."
        when :v2, :default
          formulae, casks = if args.formula? || args.vulnerable?
            [outdated_formulae, []]
          elsif args.cask?
            [[], outdated_casks]
          else
            outdated_formulae_casks
          end

          json = {
            formulae: json_info(formulae),
            casks:    json_info(casks),
          }
          # json v2.8.1 is inconsistent it how it renders empty arrays,
          # so we use `[]` for consistency:
          puts JSON.pretty_generate(json).gsub(/\[\n\n\s*\]/, "[]")

          outdated = formulae + casks
        else
          outdated = if args.formula? || args.vulnerable?
            outdated_formulae
          elsif args.cask?
            outdated_casks
          else
            outdated_formulae_casks.flatten
          end

          outdated.each { |package| print_outdated(package) }
        end

        Homebrew.failed = args.named.present? && outdated.present?
      end

      sig {
        params(formulae_or_casks: T::Array[T.any(Formula, Cask::Cask)]).returns(T::Array[T.any(Formula, Cask::Cask)])
      }
      def select_outdated(formulae_or_casks)
        formulae_or_casks.select do |formula_or_cask|
          if formula_or_cask.is_a?(Formula)
            formula_or_cask.outdated?(fetch_head: args.fetch_HEAD?, minimum_version:)
          else
            if (minimum_version = self.minimum_version.presence)
              next formula_or_cask.outdated?(minimum_version:)
            end

            cask_greedy = upgrade_greedy_cask?(args.greedy?, formula_or_cask)

            formula_or_cask.outdated?(greedy:              cask_greedy,
                                      greedy_latest:       args.greedy_latest?,
                                      greedy_auto_updates: args.greedy_auto_updates?)
          end
        end
      end

      private

      sig { returns(T.nilable(String)) }
      def minimum_version = args.minimum_version || args.min_version
    end

    require_relative "outdated/output"
    require_relative "outdated/packages"
  end
end
