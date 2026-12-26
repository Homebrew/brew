# typed: strict
# frozen_string_literal: true

require "utils/browser"
require "utils/info_display"

require "abstract_command"
require "caveats"
require "options"
require "formula"
require "formula_pin"
require "keg"
require "tab"
require "json"
require "cask/cask_base"
require "cask/caskroom"
require "utils/spdx"
require "utils/analytics"
require "deprecate_disable"
require "api"

module Homebrew
  module Cmd
    class Info < AbstractCommand
      extend ::Utils::Output::Mixin
      extend T::Generic
      extend Cacheable

      Cache = type_template { { fixed: T::Hash[Symbol, T::Array[Keg]] } }

      class NameSize < T::Struct
        const :name, String
        const :size, Integer
      end
      private_constant :NameSize

      VALID_DAYS = %w[30 90 365].freeze
      VALID_FORMULA_CATEGORIES = %w[install install-on-request build-error].freeze
      valid_categories = (VALID_FORMULA_CATEGORIES + %w[cask-install os-version])
      VALID_CATEGORIES = T.let(valid_categories.freeze, T::Array[String])

      cmd_args do
        description <<~EOS
          Show installation statistics or details about the named formulae and casks.
        EOS
        switch "--analytics",
               description: "List global Homebrew analytics data or, if specified, installation and " \
                            "build error data for <formula> (provided neither `$HOMEBREW_NO_ANALYTICS` " \
                            "nor `$HOMEBREW_NO_GITHUB_API` are set)."
        flag   "--days=",
               depends_on:  "--analytics",
               description: "How many days of analytics data to retrieve. " \
                            "The value for <days> must be `30`, `90` or `365`. The default is `30`."
        flag   "--category=",
               depends_on:  "--analytics",
               description: "Which type of analytics data to retrieve. " \
                            "The value for <category> must be `install`, `install-on-request` or `build-error`; " \
                            "`cask-install` or `os-version` may be specified if <formula> is not. " \
                            "The default is `install`."
        switch "--github-packages-downloads",
               description: "Scrape GitHub Packages download counts from HTML for a core formula.",
               hidden:      true
        switch "--github",
               description: "Open the GitHub source page for <formula> and <cask> in a browser. " \
                            "To view the history locally: `brew log -p` <formula> or <cask>"
        switch "--fetch-manifest",
               description: "Fetch GitHub Packages manifest for extra information when <formula> is not installed.",
               odisabled:   true
        flag   "--json",
               description: "Print a JSON representation. Currently the default value for <version> is `v1`." \
                            "`v1` is valid for <formula> only. `v2` is valid for both <formula> and <cask>." \
                            "See the docs for examples of using the JSON output: <https://docs.brew.sh/Querying-Brew>"
        switch "--installed",
               description: "Output a human-readable inventory of installed formulae and casks. If `--json` is " \
                            "passed, print JSON for installed formulae and, with `--json=v2`, installed casks."
        switch "--eval-all",
               depends_on:  "--json",
               description: "Evaluate all available formulae and casks, whether installed or not, to print their " \
                            "JSON.",
               env:         :eval_all,
               replacement: "the default trusted-tap behaviour",
               odisabled:   true
        switch "--variations",
               depends_on:  "--json",
               description: "Include the variations hash in each formula's JSON output."
        switch "-v", "--verbose",
               description: "Show more verbose data for <formula>, or full information with `--installed`."
        switch "--formula", "--formulae",
               description: "Treat all named arguments as formulae."
        switch "--cask", "--casks",
               description: "Treat all named arguments as casks."
        switch "--sizes",
               description: "Show the size of installed formulae and casks."

        conflicts "--installed", "--eval-all"
        conflicts "--formula", "--cask"
        conflicts "--fetch-manifest", "--cask"
        conflicts "--fetch-manifest", "--json"

        named_args [:formula, :cask]
      end

      sig { override.void }
      def run
        if args.sizes?
          if args.no_named?
            print_sizes
          else
            packages = named_info_packages
            print_sizes(formulae: packages.grep(Formula), casks: packages.grep(Cask::Cask))
          end
        elsif args.analytics?
          if args.days.present? && VALID_DAYS.exclude?(args.days)
            raise UsageError, "`--days` must be one of #{VALID_DAYS.join(", ")}."
          end

          if args.category.present?
            if args.named.present? && VALID_FORMULA_CATEGORIES.exclude?(args.category)
              raise UsageError,
                    "`--category` must be one of #{VALID_FORMULA_CATEGORIES.join(", ")} when querying formulae."
            end

            unless VALID_CATEGORIES.include?(args.category)
              raise UsageError, "`--category` must be one of #{VALID_CATEGORIES.join(", ")}."
            end
          end

          print_analytics
        elsif (json = args.json)
          print_json(json, args.no_named? && !args.installed?)
        elsif args.installed?
          [
            *(args.cask? ? [] : Formula.installed.sort),
            *(args.formula? ? [] : Cask::Caskroom.casks.sort_by(&:full_name)),
          ].each_with_index do |formula_or_cask, i|
            puts unless i.zero?

            info_formula_or_cask(formula_or_cask, quiet: !args.verbose?)
          end
        elsif args.github?
          raise FormulaOrCaskUnspecifiedError if args.no_named?

          Utils::Browser.open(*named_info_packages.map { |package| github_info(package) })
        elsif args.no_named?
          print_statistics
        else
          print_info(quiet: args.quiet?)
        end
      end
    end

    require_relative "info/resolution"
    require_relative "info/formula"
    require_relative "info/installation"
    require_relative "info/dependencies"
    require_relative "info/analytics"
    require_relative "info/packages"
    require_relative "info/json"
  end
end
