# typed: strict
# frozen_string_literal: true

require "api/env"
require "livecheck/constants"
require "livecheck/cooldown"
require "livecheck/error"
require "livecheck/progress"
require "livecheck/packages"
require "livecheck/output"
require "livecheck/throttle"
require "livecheck/livecheck_version"
require "livecheck/skip_conditions"
require "livecheck/strategy"
require "livecheck/versions"
require "livecheck/latest_version"
require "livecheck/resource_version"
require "livecheck/check_package"
require "formula_versions"
require "uri"
require "utils/git"
require "utils/output"

module Homebrew
  # The {Livecheck} module consists of methods used by the `brew livecheck`
  # command. These methods print the requested livecheck information
  # for formulae.
  module Livecheck
    extend Utils::Output::Mixin
    extend Packages
    extend Output
    extend Throttle
    extend Cooldown

    NO_CURRENT_VERSION_MSG = "Unable to identify current version"
    NO_VERSIONS_MSG = "Unable to get versions"

    UNSTABLE_VERSION_KEYWORDS = %w[
      alpha
      beta
      bpo
      dev
      experimental
      prerelease
      preview
      rc
    ].freeze
    private_constant :UNSTABLE_VERSION_KEYWORDS

    # Executes the livecheck logic for each formula/cask in the
    # `packages` array and prints the results.
    sig {
      params(packages: T::Array[T.any(Formula, Cask::Cask)], full_name: T::Boolean,
             handle_name_conflict: T::Boolean, check_resources: T::Boolean, json: T::Boolean, newer_only: T::Boolean,
             extract_plist: T::Boolean, debug: T::Boolean, quiet: T::Boolean, verbose: T::Boolean).void
    }
    def self.run_checks(packages, full_name: false, handle_name_conflict: false, check_resources: false,
                        json: false, newer_only: false, extract_plist: false, debug: false, quiet: false,
                        verbose: false)
      load_other_tap_strategies(packages)

      ambiguous_casks = []
      ambiguous_casks = ambiguous_packages(packages, full_name: true).grep(Cask::Cask) if handle_name_conflict
      ambiguous_names = []
      ambiguous_names = ambiguous_packages(packages - ambiguous_casks) unless full_name

      progress = Progress.new(total: packages.length, enabled: json && !quiet && $stderr.tty?)

      # Allow ExtractPlist strategy if only one formula/cask is being checked.
      extract_plist = true if packages.length == 1

      results = packages.filter_map.with_index do |formula_or_cask, i|
        check_package(formula_or_cask, full_name: full_name || ambiguous_names.include?(formula_or_cask),
                     ambiguous_cask: ambiguous_casks.include?(formula_or_cask), first: i.zero?, progress:,
                     check_resources:, json:, newer_only:, extract_plist:, debug:, quiet:, verbose:)
      end

      puts "No newer upstream versions." if newer_only && results.empty? && !debug && !json && !quiet

      return unless json

      progress.finish

      puts JSON.pretty_generate(results)
    end

    sig {
      params(livecheck: ::Livecheck, reference: T.nilable(::Livecheck))
        .returns([T.nilable(Regexp), T.nilable(Proc), T.nilable(Symbol)])
    }
    def self.matching_options(livecheck, reference)
      [
        livecheck.regex || reference&.regex,
        livecheck.strategy_block || reference&.strategy_block,
        livecheck.strategy || reference&.strategy,
      ]
    end
    private_class_method :matching_options

    sig { params(strategy_class: T::Class[T.anything]).returns(String) }
    def self.livecheck_strategy_names(strategy_class)
      @livecheck_strategy_names ||= T.let({}, T.nilable(T::Hash[T::Class[T.anything], String]))
      @livecheck_strategy_names[strategy_class] ||= Utils.demodulize(strategy_class.name)
    end

    sig { params(strategy_class: T::Class[T.anything]).returns(T::Array[Symbol]) }
    def self.livecheck_find_versions_parameters(strategy_class)
      @livecheck_find_versions_parameters ||= T.let({}, T.nilable(T::Hash[T::Class[T.anything], T::Array[Symbol]]))
      @livecheck_find_versions_parameters[strategy_class] ||=
        (T::Utils.signature_for_method(strategy_class.method(:find_versions))&.parameters ||
         strategy_class.method(:find_versions).parameters).map(&:second)
    end

    sig { params(package: T.any(Formula, Cask::Cask, Resource), matches: T::Hash[String, Version]).returns(T.nilable(Version)) }
    def self.latest_match(package, matches)
      latest = matches.values.max_by { |v| LivecheckVersion.create(package, v) }
      Version.new(latest) if latest
    end
    private_class_method :latest_match

    sig { params(matches: T::Hash[String, T.nilable(Version)], livecheck_defined: T::Boolean).void }
    def self.filter_unstable_versions!(matches, livecheck_defined:)
      matches.delete_if do |_match, version|
        next true if version.blank?
        next false if livecheck_defined

        UNSTABLE_VERSION_KEYWORDS.any? { |rejection| version.to_s.include?(rejection) }
      end
    end
    private_class_method :filter_unstable_versions!
  end
end
