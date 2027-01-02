# typed: strict
# frozen_string_literal: true

require "livecheck/cooldown/registry"
require "release_cooldown"

module Homebrew
  module Livecheck
    # Release cooldowns for package registries that provide publication dates.
    module Cooldown
      extend T::Helpers

      requires_ancestor { T.class_of(Livecheck) }

      # Returns the eligible version and any newer release skipped due to cooldown.
      # A missing result means livecheck found no version. A nil first element
      # means no release at or above the current version passed both checks.
      sig {
        params(
          formula_or_cask:            T.any(Formula, Cask::Cask),
          current:                    T.nilable(T.any(Version, Cask::DSL::Version)),
          referenced_formula_or_cask: T.nilable(T.any(Formula, Cask::Cask)),
        ).returns(T.nilable([T.nilable(Version), T.nilable(Version)]))
      }
      def bump_versions(formula_or_cask, current, referenced_formula_or_cask: nil)
        version_info = latest_version(formula_or_cask, referenced_formula_or_cask:, json: true, verbose: true)
        return unless version_info&.dig(:latest)

        latest = version_info.fetch(:latest_throttled) { version_info[:latest] }
        return [nil, nil] unless latest

        latest = Version.new(latest)

        apply_version_cooldown(formula_or_cask, current, referenced_formula_or_cask, version_info, latest)
      end

      private

      sig {
        params(formula_or_cask: T.any(Formula, Cask::Cask),
               current: T.nilable(T.any(Version, Cask::DSL::Version)),
               referenced_formula_or_cask: T.nilable(T.any(Formula, Cask::Cask)),
               version_info: T::Hash[Symbol, T.untyped], latest: Version)
          .returns(T.nilable([T.nilable(Version), T.nilable(Version)]))
      }
      def apply_version_cooldown(formula_or_cask, current, referenced_formula_or_cask, version_info, latest)
        livecheck = formula_or_cask.livecheck
        # Only a patch throttle set on the package itself bypasses cooldown.
        return [latest, nil] if !current || livecheck.throttle

        strategy = version_info.dig(:meta, :strategy)
        latest_str = latest.to_s
        current_str = current.to_s
        return [latest, nil] unless version_newer?(strategy, latest_str, current_str)

        regex, block = matching_options(livecheck, referenced_formula_or_cask&.livecheck)
        registry_latest = version_info[:registry_latest] || latest_str
        url = version_info.dig(:meta, :url, :strategy)
        original_url = version_info.dig(:meta, :url, :original)
        # For latest-only strategies, give the block each historical release
        # in the same format as the latest response.
        releases = case strategy
        when "Crate"
          crate_release_history(version_info[:releases].to_a, current_str)
        when "Npm"
          npm_releases(url, current: current_str, custom_block: !block.nil?)
        when "Pypi"
          history, registry_latest = pypi_release_history(original_url, url, version_info[:content],
                                                          current: current_str, latest: latest_str,
                                                          custom_block: !block.nil?, regex:)
          block ||= Strategy::Pypi::DEFAULT_BLOCK if regex
          history
        when "RubyGems"
          rubygems_release_history(original_url, url, current_str, custom_block: !block.nil?)
        end
        return [latest, nil] unless releases

        versions = release_versions(releases, registry_latest, latest_str, regex, block)
        return [latest, nil] unless versions

        cooldown_version = eligible_version(formula_or_cask, versions, strategy, latest: latest_str,
                                            current: current_str, throttle_rate: version_info.dig(:meta, :throttle),
                                            days: version_info.dig(:meta, :throttle_days))
        return [nil, latest] unless cooldown_version

        skipped = latest if version_newer?(strategy, latest_str, cooldown_version)
        [Version.new(cooldown_version), skipped]
      end

      sig {
        params(releases: T::Array[Release], registry_latest: T.nilable(String), latest: String,
               regex: T.nilable(Regexp), block: T.nilable(Proc)).returns(T.nilable(T::Array[String]))
      }
      def release_versions(releases, registry_latest, latest, regex, block)
        cutoff = DateTime.now - Homebrew::RELEASE_COOLDOWN_DAYS
        # Check the already-matched release before running blocks on older metadata.
        releases.select! { |_, date, _| date && DateTime.parse(date) < cutoff }
        return if releases.assoc(registry_latest)

        releases.flat_map do |raw, _, data|
          next [raw] unless data

          matches = Strategy::Json.versions_from_content(data, regex, &block)
          return nil if matches.include?(latest)

          matches
        end
      end

      sig {
        params(original_url: T.nilable(String), url: T.nilable(String), content: T.nilable(String),
               current: String, latest: String, custom_block: T::Boolean, regex: T.nilable(Regexp))
          .returns([T.nilable(T::Array[Release]), T.nilable(String)])
      }
      def pypi_release_history(original_url, url, content, current:, latest:, custom_block:, regex:)
        suffix = original_url.to_s[Strategy::Pypi::URL_MATCH_REGEX, :suffix]
        return [nil, nil] unless suffix

        content = cooldown_content(url, content)
        return [nil, nil] if content.blank?

        pypi_releases(content, suffix, current:, latest:, custom_block:, regex:)
      end

      sig {
        params(original_url: T.nilable(String), url: T.nilable(String), current_str: String,
               custom_block: T::Boolean)
          .returns(T.nilable(T::Array[Release]))
      }
      def rubygems_release_history(original_url, url, current_str, custom_block:)
        match = Strategy::RubyGems::URL_MATCH_REGEX.match(original_url.to_s)
        return unless match
        return if (content = cooldown_content(url&.sub(%r{/latest\.json\z}, ".json"))).blank?

        rubygems_releases(content, match[:platform] || "ruby", current: current_str, custom_block:)
      end

      sig {
        params(releases: T::Array[[String, T.nilable(String), String]], current_str: String)
          .returns(T::Array[Release])
      }
      def crate_release_history(releases, current_str)
        current_is_prerelease = Semver.prerelease?(current_str)
        releases.filter_map do |raw, date, match|
          next if !current_is_prerelease && Semver.prerelease?(raw)

          [match, date, nil]
        end
      end

      sig {
        params(formula_or_cask: T.any(Formula, Cask::Cask), versions: T::Array[String], strategy: T.nilable(String),
               latest: String, current: String, throttle_rate: T.nilable(Integer), days: T.nilable(Integer))
          .returns(T.nilable(String))
      }
      def eligible_version(formula_or_cask, versions, strategy, latest:, current:, throttle_rate:, days:)
        # Either throttle can allow a release when the patch throttle is inherited.
        throttle_rate = nil if throttle_rate && days && throttle_interval_elapsed?(formula_or_cask, days)

        eligible = versions.select do |version_str|
          next false unless version_at_least?(strategy, latest, version_str)
          next false unless version_at_least?(strategy, version_str, current)

          !throttle_rate || throttle_allows_bump?(formula_or_cask, version_str, throttle_rate:)
        end
        eligible.max { |left, right| compare_versions_for_strategy(strategy, left, right) || 0 }
      end
    end
  end
end
