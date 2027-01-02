# typed: strict
# frozen_string_literal: true

module Cask
  class Cask
    AUTO_UPDATES_BAD_BUNDLE_VERSIONS = %w[0 0.0].freeze
    private_constant :AUTO_UPDATES_BAD_BUNDLE_VERSIONS

    # Dot-separated numbers such as 4.1.4, the only version format that can be ordered reliably.
    PLAIN_VERSION_REGEX = /\A\d+(?:\.\d+)*\z/
    private_constant :PLAIN_VERSION_REGEX

    # Only the first difference in the leading numeric segments determines the order.
    sig { params(installed: T::Array[String], tap: T::Array[String]).returns(T.nilable(Integer)) }
    def self.compare_numeric_prefixes(installed, tap)
      installed.zip(tap)
               .take_while { |segments| segments.all?(/\A\d+\z/) }
               .map { |left, right| left.to_i <=> right.to_i }
               .find(&:nonzero?)
    end

    private

    sig { params(version: T.nilable(String)).returns(T.nilable(String)) }
    def usable_bundle_version(version)
      version unless AUTO_UPDATES_BAD_BUNDLE_VERSIONS.include?(version)
    end

    sig { params(installed: T.nilable(String), versions: T::Array[DSL::Version]).returns(T::Array[T.nilable(Integer)]) }
    def compare_bundle_versions(installed, versions)
      versions.map { |candidate| compare_version_strings(installed, candidate) }
    end

    sig {
      params(installed_version: String, on_self_update: T.nilable(T.proc.params(cask: Cask, installed: Cask).void))
        .returns(T::Boolean)
    }
    def auto_updates_bundle_outdated?(installed_version, &on_self_update)
      caskfile = installed_caskfile
      version = self.version
      return false if caskfile.nil? || version.nil?

      installed_cask, can_refresh = installed_app_for_update(caskfile)
      return false if installed_cask.nil? || !installed_cask.artifacts.one?(Artifact::App)

      installed_short_version = usable_bundle_version(installed_cask.bundle_short_version)
      raw_bundle_version = usable_bundle_version(installed_cask.bundle_long_version)
      return false if installed_short_version.nil? && raw_bundle_version.nil?

      tap_versions = version.csv
      tap_builds = tap_versions.drop(1)
      exact_versions, installed_bundle_version =
        bundle_versions_for_comparison(installed_short_version, raw_bundle_version, tap_builds)

      refresh = self_update_callback(installed_version, can_refresh:, &on_self_update)
      if exact_versions.include?(version)
        refresh&.call(self, installed_cask)
        return false
      end

      tap_short_version = tap_versions.first.to_s.presence || version.to_s
      short_comparison = compare_version_strings(installed_short_version, tap_short_version)
      build_outdated = compare_tap_builds(installed_bundle_version, tap_builds, short_comparison)
      return build_outdated unless build_outdated.nil?

      if matches_recorded_bundle?(installed_cask, installed_version, installed_short_version, raw_bundle_version,
                                  installed_bundle_version)
        return recorded_version_outdated?(installed_version)
      end

      if refresh && newer_bundle_version?(installed_version, installed_short_version, version, short_comparison)
        refresh.call(self, installed_cask)
      end

      bundle_version_outdated?(installed_version, installed_short_version, installed_bundle_version,
                               tap_versions, tap_short_version, short_comparison:)
    rescue ErrorDuringExecution
      false
    end

    sig {
      params(installed_version: String, can_refresh: T::Boolean,
             on_self_update: T.nilable(T.proc.params(cask: Cask, installed: Cask).void))
        .returns(T.nilable(T.proc.params(cask: Cask, installed: Cask).void))
    }
    def self_update_callback(installed_version, can_refresh:, &on_self_update)
      return if !can_refresh || !on_self_update || pinned?

      on_self_update if recorded_version_outdated?(installed_version)
    end

    sig {
      params(
        installed_short_version: T.nilable(String),
        raw_bundle_version:      T.nilable(String),
        tap_builds:              T::Array[DSL::Version],
      ).returns([T::Array[String], T.nilable(String)])
    }
    def bundle_versions_for_comparison(installed_short_version, raw_bundle_version, tap_builds)
      bundle_versions = [installed_short_version, raw_bundle_version].compact
      exact_versions = [*bundle_versions, bundle_versions.join(","), bundle_versions.join("-")]
      installed_bundle_version = raw_bundle_version
      # JetBrains apps prefix the numeric bundle build with a product code.
      if tap_builds.present? && tap_builds.all?(PLAIN_VERSION_REGEX)
        installed_bundle_version = raw_bundle_version&.sub(/\A[A-Z]+-(\d+(?:\.\d+)*)\z/, '\1')
        exact_versions << [installed_short_version, installed_bundle_version].compact.join(",") if tap_builds.one?
      end
      [exact_versions, installed_bundle_version]
    end

    sig {
      params(installed_version: String, installed_short_version: T.nilable(String), version: DSL::Version,
             short_comparison: T.nilable(Integer)).returns(T::Boolean)
    }
    def newer_bundle_version?(installed_version, installed_short_version, version, short_comparison)
      return false unless short_comparison&.positive?

      # An app that updated itself past the cask cannot be reinstalled at its own version, so
      # its stale record moves to the cask's version, the newest one Homebrew can describe.
      # Version order is only trusted between plain versions with the same number of parts:
      # `0.8.2 EAP 1` sorts above `0.8.2` but is an older release.
      versions = [installed_version, installed_short_version.to_s, version.to_s]
      versions.all?(PLAIN_VERSION_REGEX) && versions.map { it.count(".") }.uniq.one?
    end

    sig {
      params(installed_bundle_version: T.nilable(String), tap_builds: T::Array[DSL::Version],
             short_comparison: T.nilable(Integer)).returns(T.nilable(T::Boolean))
    }
    def compare_tap_builds(installed_bundle_version, tap_builds, short_comparison)
      return if tap_builds.empty? || !short_comparison&.zero?

      comparisons = compare_bundle_versions(installed_bundle_version, tap_builds)
      return false if comparisons.intersect?([0, 1])
      return true if comparisons.all?(-1)

      nil
    end

    sig { params(caskfile: Pathname).returns([T.nilable(Cask), T::Boolean]) }
    def installed_app_for_update(caskfile)
      [CaskLoader.load_from_installed_caskfile(caskfile, api_fallback: false), true]
    rescue CaskInvalidError, CaskUnavailableError, MethodDeprecatedError, JSON::ParserError
      # The receipt identifies the app but can omit installation artifacts such as pkg.
      receipt = CaskLoader.load_installed_tab(CaskLoader.token_from_path(caskfile))
      return [nil, false] if receipt.uninstall_artifacts.blank?

      [CaskLoader.recover_from_installed_caskfile(caskfile, tab: receipt), false]
    end

    sig {
      params(installed_cask: Cask, installed_version: String, installed_short_version: T.nilable(String),
             raw_bundle_version: T.nilable(String), installed_bundle_version: T.nilable(String)).returns(T::Boolean)
    }
    def matches_recorded_bundle?(installed_cask, installed_version, installed_short_version, raw_bundle_version,
                                 installed_bundle_version)
      # An app still reporting the versions recorded at installation, or an exact match with the
      # recorded short version and build, identifies the cask's version scheme.
      app_unchanged = tab.source.values_at("bundle_short_version", "bundle_version") ==
                      [installed_cask.bundle_short_version, installed_cask.bundle_long_version]
      return true if app_unchanged

      recorded_short_version, recorded_build = installed_version.split(",")
      recorded_short_version == installed_short_version &&
        [raw_bundle_version, installed_bundle_version].compact.include?(recorded_build)
    end

    sig {
      params(installed_version: String, installed_short_version: T.nilable(String),
             installed_bundle_version: T.nilable(String), tap_versions: T::Array[DSL::Version],
             tap_short_version: String, short_comparison: T.nilable(Integer)).returns(T::Boolean)
    }
    def bundle_version_outdated?(installed_version, installed_short_version, installed_bundle_version,
                                 tap_versions, tap_short_version, short_comparison:)
      # Some apps split a cask version like 2.61-2057 across the short
      # version and bundle version fields.
      if installed_short_version && installed_bundle_version
        combined_version = "#{installed_short_version}-#{installed_bundle_version}"
        combined_version_comparisons = compare_bundle_versions(combined_version, tap_versions).compact
        return false if combined_version_comparisons.include?(0)
        return false if combined_version_comparisons.present? && combined_version_comparisons.exclude?(-1)
        return false if combined_version_comparisons.empty? &&
                        installed_short_version == tap_short_version.rpartition("-").first
      end

      return false if compare_version_strings(installed_bundle_version, tap_short_version)&.zero?

      return short_comparison.negative? if short_comparison

      if tap_versions.one? && installed_short_version == installed_version
        return Version.new(installed_version) < Version.new(tap_short_version)
      end

      build_comparisons = compare_bundle_versions(installed_bundle_version, tap_versions).compact
      return false if build_comparisons.include?(0)

      compare_builds_with_numeric_prefixes?(installed_short_version, tap_short_version, build_comparisons)
    end

    sig {
      params(installed_short_version: T.nilable(String), tap_short_version: String,
             build_comparisons: T::Array[Integer])
        .returns(T::Boolean)
    }
    def compare_builds_with_numeric_prefixes?(installed_short_version, tap_short_version, build_comparisons)
      short_segments = installed_short_version.to_s.split(".")
      tap_segments = tap_short_version.split(".")
      # A single number may identify the build. Prefer a comparable build in that case.
      if build_comparisons.empty? || (short_segments.size > 1 && tap_segments.size > 1)
        case Cask.compare_numeric_prefixes(short_segments, tap_segments)
        when 1 then return false
        when -1 then return build_comparisons.all?(&:negative?)
        end
      end

      build_comparisons.include?(-1)
    end
  end
end
