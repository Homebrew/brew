# typed: strict
# frozen_string_literal: true

require "api/env"
require "abstract_command"
require "bump"
require "bump_version_parser"
require "livecheck/livecheck"
require "release_cooldown"
require "utils/curl"
require "utils/github/actions"
require "utils/repology"

module Homebrew
  module DevCmd
    class Bump < AbstractCommand
      MAX_CONSECUTIVE_GITHUB_API_ERRORS = 5
      MAX_GITHUB_API_RETRIES = 3
      LIVECHECK_MESSAGE_REGEX = /^(?:error:|skipped|unable to get(?: throttled)? versions)/i
      NEWER_THAN_UPSTREAM_MSG = " (newer than upstream)"

      class ResourceVersionInfo < T::Struct
        const :name, String
        const :current_version, String
        const :latest_version, T.nilable(String)
        const :outdated, T::Boolean
        const :newer_than_upstream, T::Boolean
        const :error, T.nilable(String)
      end

      class VersionBumpInfo < T::Struct
        const :type, Symbol
        const :deprecated, T::Hash[Symbol, T::Boolean], default: {}
        const :multiple_versions, T::Hash[Symbol, T::Boolean], default: {}
        const :version_name, String
        const :current_version, BumpVersionParser
        const :new_version, BumpVersionParser
        const :resource_versions, T::Array[ResourceVersionInfo], default: []
        const :repology_latest, T.any(String, Version)
        const :newer_than_upstream, T::Hash[Symbol, T::Boolean], default: {}
        const :cooldown_skipped_versions, T::Hash[Symbol, Version], default: {}
        const :duplicate_pull_requests, T.nilable(T.any(T::Array[String], String))
        const :open_bump_pull_requests, T.nilable(T.any(T::Array[String], String))

        sig { params(type: Symbol).returns(String) }
        def version_notes(type)
          notes = +""
          notes << NEWER_THAN_UPSTREAM_MSG if newer_than_upstream[type]
          notes << " (deprecated)" if deprecated[type]
          notes
        end
      end

      cmd_args do
        description <<~EOS
          Displays out-of-date packages and the latest version available. If the
          returned current and livecheck versions differ or when querying specific
          packages, also displays whether a pull request has been opened with the URL.
        EOS
        switch "--full-name",
               description: "Print formulae/casks with fully-qualified names."
        switch "--no-pull-requests",
               description: "Do not retrieve pull requests from GitHub."
        switch "--auto",
               description: "Read the list of formulae/casks from the tap autobump list.",
               hidden:      true
        switch "--no-autobump",
               description: "Ignore formulae/casks in autobump list (official repositories only)."
        switch "--formula", "--formulae",
               description: "Check only formulae."
        switch "--cask", "--casks",
               description: "Check only casks."
        switch "--eval-all",
               description: "Evaluate all available formulae and casks.",
               env:         :eval_all,
               replacement: "the default trusted-tap behaviour",
               odisabled:   true
        switch "--repology",
               description: "Use Repology to check for outdated packages."
        flag   "--tap=",
               description: "Check formulae and casks within the given tap, specified as <user>`/`<repo>."
        switch "--installed",
               description: "Check formulae and casks that are currently installed."
        switch "--no-fork",
               # odeprecated: true,
               description: "Don't try to fork the repository."
        switch "--open-pr",
               # odeprecated: true,
               description: "Open a pull request for the new version if none have been opened yet."
        flag   "--write-pr-to=",
               description: "With `--formula` or `--cask`, write one JSON file per proposed pull request in " \
                            "<directory> for later publication."
        flag   "--prepare-prs=", hidden: true
        flag   "--commit-pr-from=", hidden: true
        switch "--sign-pr", hidden: true
        flag   "--start-with=",
               description: "Letter or word that the list of package results should alphabetically follow."
        switch "--bump-synced",
               description: "Bump additional formulae marked as synced with the given formulae."

        conflicts "--formula", "--cask"
        conflicts "--tap", "--installed"
        conflicts "--tap", "--no-autobump"
        conflicts "--installed", "--eval-all"
        conflicts "--installed", "--auto"
        conflicts "--no-pull-requests", "--open-pr"
        conflicts "--no-pull-requests", "--write-pr-to="
        conflicts "--open-pr", "--write-pr-to=", "--prepare-prs=", "--commit-pr-from=", "--sign-pr"

        named_args [:formula, :cask], without_api: true
      end

      sig { override.void }
      def run
        # Formulae and casks may share a name and therefore a proposal file.
        if args.write_pr_to && !args.formula? && !args.cask?
          raise UsageError, "`--write-pr-to` requires `--formula` or `--cask`."
        end

        if args.prepare_prs || args.commit_pr_from || args.sign_pr?
          return run_autobump
        end

        Utils::GemSetup.install_bundler_gems!(groups: ["livecheck"])

        Homebrew::API.with_no_api_env do
          excluded_autobump = []
          if args.no_autobump? && args.no_named?
            excluded_autobump.concat(autobumped_formulae_or_casks(CoreTap.instance)) if args.formula?
            excluded_autobump.concat(autobumped_formulae_or_casks(CoreCaskTap.instance, casks: true)) if args.cask?
          end

          formulae_and_casks = packages_to_bump

          if (start_with = args.start_with)
            formulae_and_casks.select! do |formula_or_cask|
              Utils.name_or_token(formula_or_cask).start_with?(start_with)
            end
          end

          formulae_and_casks = formulae_and_casks.sort_by do |formula_or_cask|
            Utils.name_or_token(formula_or_cask)
          end

          formulae_and_casks -= excluded_autobump

          check_repology_support

          handle_formulae_and_casks(formulae_and_casks)
        end
      end

      private

      sig { void }
      def check_repology_support
        return if !args.repology? || Utils::Curl.curl_supports_tls13?

        begin
          Formula["curl"].ensure_installed!(reason: "Repology queries") unless HOMEBREW_BREWED_CURL_PATH.exist?
        rescue FormulaUnavailableError
          opoo "A newer `curl` is required for Repology queries."
        end
      end

      sig { void }
      def run_autobump
        autobump_tap = Tap.fetch(args.tap || (args.cask? ? "Homebrew/cask" : "Homebrew/core"))
        if (file = args.prepare_prs)
          return Homebrew::Bump.prepare_prs(file, autobump_tap, casks: args.cask?)
        elsif (file = args.commit_pr_from)
          raise UsageError, "Specify one prepared formula or cask." if args.named.size != 1

          Utils::GemSetup.install_bundler_gems!(groups: ["ast"])
          return Homebrew::API.with_no_api_env do
            Homebrew::Bump.commit_prepared_pr(file, args.named.fetch(0), autobump_tap, casks: args.cask?)
          end
        end

        Homebrew::Bump.sign_pr(autobump_tap)
      end
    end

    require_relative "bump/selection"
    require_relative "bump/architecture"
    require_relative "bump/systems"
    require_relative "bump/pull_request"
    require_relative "bump/output"
    require_relative "bump/versions"
    require_relative "bump/packages"
    require_relative "bump/upstream"
    require_relative "bump/resources"
  end
end
