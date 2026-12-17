# typed: strict
# frozen_string_literal: true

require "api/env"
require "livecheck/constants"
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
require "livecheck/run_checks"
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

    sig { params(strategy_class: T::Class[Strategic]).returns(String) }
    def self.livecheck_strategy_names(strategy_class)
      @livecheck_strategy_names ||= T.let({}, T.nilable(T::Hash[T::Class[Strategic], String]))
      @livecheck_strategy_names[strategy_class] ||= Utils.demodulize(strategy_class.name)
    end

    sig { params(strategy_class: T::Class[Strategic]).returns(T::Array[Symbol]) }
    def self.livecheck_find_versions_parameters(strategy_class)
      @livecheck_find_versions_parameters ||= T.let({}, T.nilable(T::Hash[T::Class[Strategic], T::Array[Symbol]]))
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
