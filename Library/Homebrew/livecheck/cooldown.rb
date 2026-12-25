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

      PYPI_UNSTABLE_VERSION_REGEX = /^(?:\d+!)?\d+(?:\.\d+)*(?:a|b|rc)\d+|\.dev\d+$/i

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

        livecheck = formula_or_cask.livecheck
        # Only a patch throttle set on the package itself bypasses cooldown.
        return [latest, nil] if !current || livecheck.throttle

        strategy = version_info.dig(:meta, :strategy)
        latest_str = latest.to_s
        current_str = current.to_s
        return [latest, nil] unless compare_versions_for_strategy(strategy, latest_str, current_str)&.positive?

        reference = referenced_formula_or_cask&.livecheck
        regex = livecheck.regex || reference&.regex
        block = livecheck.strategy_block || reference&.strategy_block
        registry_latest = version_info[:registry_latest] || latest_str
        url = version_info.dig(:meta, :url, :strategy)
        original_url = version_info.dig(:meta, :url, :original)
        # For latest-only strategies, give the block each historical release
        # in the same format as the latest response.
        releases = case strategy
        when "Crate"
          current_is_prerelease = Semver.prerelease?(current_str)
          version_info[:releases].to_a.filter_map do |raw, date, match|
            next if !current_is_prerelease && Semver.prerelease?(raw)

            [match, date]
          end
        when "Npm"
          return [latest, nil] if (content = cooldown_content(url&.delete_suffix("/latest"))).blank?

          current_is_prerelease = Semver.prerelease?(current_str)
          json = Strategy::Json.parse_json(content)
          json["time"].to_h.except("created", "modified").filter_map do |version_str, date_str|
            next if !current_is_prerelease && Semver.prerelease?(version_str)

            data = json.dig("versions", version_str) || { "version" => version_str } if block
            [version_str, date_str, data]
          end
        when "Pypi"
          suffix = Strategy::Pypi::URL_MATCH_REGEX.match(original_url.to_s)&.[](:suffix)
          return [latest, nil] unless suffix
          return [latest, nil] if (content = cooldown_content(url, version_info[:content])).blank?

          current_is_prerelease = current_str.match?(PYPI_UNSTABLE_VERSION_REGEX)
          json = Strategy::Json.parse_json(content)
          history = json["releases"].to_h
          registry_latest = json.dig("info", "version")
          if block && registry_latest != latest_str
            # The block may have selected a release key or transformed info.version.
            # Check both possible sources before trying older releases.
            history = history.slice(latest_str, registry_latest).merge(history)
            registry_latest = nil
          end
          block ||= Strategy::Pypi::DEFAULT_BLOCK if regex
          history.flat_map do |version_str, assets|
            next [] if !current_is_prerelease && version_str.match?(PYPI_UNSTABLE_VERSION_REGEX)

            if block
              data = json.merge("info"     => json["info"].to_h.merge("version" => version_str),
                                "releases" => { version_str => assets }, "urls" => assets)
            end
            assets.filter_map do |asset|
              next if asset["yanked"] || !asset["url"]&.end_with?(suffix)

              [version_str, asset["upload_time_iso_8601"], data]
            end
          end
        when "RubyGems"
          match = Strategy::RubyGems::URL_MATCH_REGEX.match(original_url.to_s)
          return [latest, nil] unless match
          return [latest, nil] if (content = cooldown_content(url&.sub(%r{/latest\.json\z}, ".json"))).blank?

          json = Strategy::Json.parse_json(content)
          return [latest, nil] unless json.is_a?(Array)

          current_is_prerelease = Gem::Version.correct?(current_str) && Gem::Version.new(current_str).prerelease?
          json.filter_map do |release|
            next if release["platform"] != (match[:platform] || "ruby")
            next if release["prerelease"] && !current_is_prerelease

            data = release.merge("version" => release["number"]) if block
            [release["number"], release["created_at"], data]
          end
        end
        return [latest, nil] unless releases

        cutoff = DateTime.now - Homebrew::RELEASE_COOLDOWN_DAYS
        # Check the already-matched release before running blocks on older metadata.
        releases.select! { |_, date, _| date && DateTime.parse(date) < cutoff }
        return [latest, nil] if releases.any? { |raw,| raw == registry_latest }

        versions = releases.flat_map do |raw, _, data|
          next [raw] unless data

          matches = Strategy::Json.versions_from_content(data, regex, &block)
          return [latest, nil] if matches.include?(latest_str)

          matches
        end

        # Either throttle can allow a release when the patch throttle is inherited.
        throttle_rate = version_info.dig(:meta, :throttle)
        days = version_info.dig(:meta, :throttle_days)
        throttle_rate = nil if throttle_rate && days && throttle_interval_elapsed?(formula_or_cask, days)

        eligible = versions.select do |version_str|
          next false unless version_at_least?(strategy, latest_str, version_str)
          next false unless version_at_least?(strategy, version_str, current_str)

          !throttle_rate || throttle_allows_bump?(formula_or_cask, version_str, throttle_rate:)
        end
        cooldown_version = eligible.max { |left, right| compare_versions_for_strategy(strategy, left, right) || 0 }
        return [nil, latest] unless cooldown_version

        skipped = latest if compare_versions_for_strategy(strategy, cooldown_version, latest_str)&.negative?
        [Version.new(cooldown_version), skipped]
      end
    end
  end
end
