# typed: strict
# frozen_string_literal: true

require "api"
require "fileutils"
require "github_packages"
require "utils/analytics"
require "utils/analytics/influx"
require "utils/analytics/formula_history"
require "utils/analytics/repository"
require "utils/analytics/releases"
require "utils/github"

module Utils
  module Analytics
    # Assemble cached analytics reports and write their API data.
    class API
      CATEGORIES = %w[
        build-error install install-on-request
        core-build-error core-install core-install-on-request
        cask-install core-cask-install os-version
        homebrew-devcmdrun-developer homebrew-env-config homebrew-os-arch-ci
        homebrew-os-arch-level-ci homebrew-prefixes homebrew-versions
        brew-command-run brew-command-run-options brew-test-bot-test
      ].freeze
      MEASUREMENTS = T.let({
        "install"                  => :formula_install,
        "install-on-request"       => :formula_install_on_request,
        "os-version"               => :os_versions,
        "brew-command-run"         => :command_run,
        "brew-command-run-options" => :command_run_options,
        "brew-test-bot-test"       => :test_bot_test,
      }.freeze, T::Hash[String, Symbol])

      DAYS = %w[30 90 365].freeze
      MAX_RETRIES = 3

      sig {
        params(history: T.nilable(String), homebrew_site: T.nilable(String), legacy_homebrew: T.nilable(String),
               github_packages_limit: Integer).void
      }
      def initialize(history: nil, homebrew_site: nil, legacy_homebrew: nil, github_packages_limit: 1000)
        @history = history
        @homebrew_site = homebrew_site
        @legacy_homebrew = legacy_homebrew
        @github_packages_limit = github_packages_limit
        @github_query_credit = T.let(0, Integer)
      end

      sig { void }
      def generate
        generate_influx
        generate_repositories
        generate_releases
        generate_formula_history
        generate_github_packages
      end
    end

    require_relative "api/packages"
    require_relative "api/releases"
    require_relative "api/activity"
    require_relative "api/repositories"
  end
end
