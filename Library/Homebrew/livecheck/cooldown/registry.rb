# typed: strict
# frozen_string_literal: true

require "semver"
require "utils/curl"

module Homebrew
  module Livecheck
    module Cooldown
      PYPI_UNSTABLE_VERSION_REGEX = /^(?:\d+!)?\d+(?:\.\d+)*(?:a|b|rc)\d+|\.dev\d+$/i

      Release = T.type_alias { [String, T.nilable(String), T.nilable(T::Hash[String, T.anything])] }

      # Retain the registry data needed to apply cooldowns to matched versions.
      sig {
        params(strategy: T.nilable(String), data: T::Hash[Symbol, Object], matches: T::Hash[String, Version],
               custom_block: T::Boolean).returns(T::Hash[Symbol, T.anything])
      }
      def registry_metadata(strategy, data, matches, custom_block: false)
        case strategy
        when "Crate", "Pypi"
          registry = data.slice(:content)
          if (releases = data[:releases]).is_a?(Array)
            registry[:releases] = releases.select { |_, _, match| matches.key?(match) }
          end
          registry
        when "Npm", "RubyGems"
          return {} unless custom_block
          return {} unless (content = data[:content]).is_a?(String)

          { registry_latest: Strategy::Json.parse_json(content)["version"] }
        else
          {}
        end
      end

      sig { params(url: T.nilable(String), current: String, custom_block: T::Boolean).returns(T.nilable(T::Array[Release])) }
      def npm_releases(url, current:, custom_block:)
        return if (content = cooldown_content(url&.delete_suffix("/latest"))).blank?

        current_is_prerelease = Semver.prerelease?(current)
        json = Strategy::Json.parse_json(content)
        json["time"].to_h.except("created", "modified").filter_map do |version_str, date_str|
          next if !current_is_prerelease && Semver.prerelease?(version_str)

          data = json.dig("versions", version_str) || { "version" => version_str } if custom_block
          [version_str, date_str, data]
        end
      end

      # PyPI blocks can inspect the release files as well as info.version.
      sig {
        params(content: String, suffix: String, current: String, latest: String, custom_block: T::Boolean,
               regex: T.nilable(Regexp))
          .returns([T::Array[Release], T.nilable(String)])
      }
      def pypi_releases(content, suffix, current:, latest:, custom_block: false, regex: nil)
        current_is_prerelease = current.match?(PYPI_UNSTABLE_VERSION_REGEX)
        json = Strategy::Json.parse_json(content)
        history = json["releases"].to_h
        registry_latest = json.dig("info", "version")
        if custom_block && registry_latest != latest
          # The block may have selected a release key or transformed info.version.
          # Check both possible sources before trying older releases.
          history = history.slice(latest, registry_latest).merge(history)
          registry_latest = nil
        end
        releases = history.flat_map do |version_str, assets|
          next [] if !current_is_prerelease && version_str.match?(PYPI_UNSTABLE_VERSION_REGEX)

          if custom_block || regex
            data = json.merge("info"     => json["info"].to_h.merge("version" => version_str),
                              "releases" => { version_str => assets }, "urls" => assets)
          end
          assets.filter_map do |asset|
            next if asset["yanked"] || !asset["url"]&.end_with?(suffix)

            [version_str, asset["upload_time_iso_8601"], data]
          end
        end
        [releases, registry_latest]
      end

      # RubyGems publishes separate builds of each release for different platforms.
      sig {
        params(content: String, platform: String, current: String, custom_block: T::Boolean)
          .returns(T.nilable(T::Array[Release]))
      }
      def rubygems_releases(content, platform, current:, custom_block: false)
        json = Strategy::Json.parse_json(content)
        return unless json.is_a?(Array)

        current_is_prerelease = Gem::Version.correct?(current) && Gem::Version.new(current).prerelease?
        json.filter_map do |release|
          next if release["platform"] != platform
          next if release["prerelease"] && !current_is_prerelease

          data = release.merge("version" => release["number"]) if custom_block
          [release["number"], release["created_at"], data]
        end
      end

      private

      sig { params(strategy: T.nilable(String), left: String, right: String).returns(T.nilable(Integer)) }
      def compare_versions_for_strategy(strategy, left, right)
        return Semver.compare(left, right) if strategy == "Npm"

        Version.new(left) <=> Version.new(right)
      end

      sig { params(strategy: T.nilable(String), version: String, other: String).returns(T::Boolean) }
      def version_newer?(strategy, version, other)
        compare_versions_for_strategy(strategy, version, other)&.positive? || false
      end

      sig { params(strategy: T.nilable(String), version: String, minimum: String).returns(T::Boolean) }
      def version_at_least?(strategy, version, minimum)
        comparison = compare_versions_for_strategy(strategy, version, minimum)
        !comparison.nil? && !comparison.negative?
      end

      # Returns release metadata already fetched by livecheck or fetches it.
      sig { params(url: T.nilable(String), content: T.nilable(String)).returns(T.nilable(String)) }
      def cooldown_content(url, content = nil)
        return content if content
        return unless url

        stdout, _stderr, status = Utils::Curl.curl_output(
          *Utils::Curl.curl_fail_with_body_args, "--compressed", "--location", "--max-redirs", "5", "--silent", url,
          connect_timeout: 15, max_time: 55, timeout: 60, retries: 0
        ).to_a
        stdout.scrub if status.success?
      end
    end
  end
end
