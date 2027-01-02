# typed: strict
# frozen_string_literal: true

module Homebrew
  class Cleanup
    class << self
      private

      sig { params(formula: Formula).returns(T::Set[String]) }
      def excluded_versions_from_cleanup(formula)
        @excluded_versions_from_cleanup ||= T.let({}, T.nilable(T::Hash[String, T::Set[String]]))
        @excluded_versions_from_cleanup[formula.name] ||= begin
          eligible_kegs_for_cleanup = formula.eligible_kegs_for_cleanup(quiet: true)
          Set.new((formula.installed_kegs - eligible_kegs_for_cleanup).map { |keg| keg.version.to_s })
        end
      end

      sig { params(name: String).returns(T::Boolean) }
      def valid_cache_formula_name?(name)
        %w[. ..].exclude?(name) && name.match?(/\A#{HOMEBREW_TAP_FORMULA_NAME_REGEX}\z/o)
      end

      sig { params(pathname: Pathname, scrub: T::Boolean).returns(T::Boolean) }
      def stale_formula?(pathname, scrub)
        return false unless HOMEBREW_CELLAR.directory?

        parsed = cached_formula_version(pathname)
        return false unless parsed

        formula_name, version = parsed

        formula = cached_formula(formula_name)
        if formula.blank? && formula_name.delete_suffix!("_bottle_manifest")
          return stale_bottle_manifest?(formula_name, version, scrub)
        end

        return false if formula.blank?

        stale_formula_file?(pathname, version, formula, scrub:)
      end

      sig { params(pathname: Pathname, version: Version, formula: Formula, scrub: T::Boolean).returns(T::Boolean) }
      def stale_formula_file?(pathname, version, formula, scrub:)
        resource_name = pathname.basename.to_s[/\A.*?--(.*?)--?(?:#{Regexp.escape(version.to_s)})/, 1]

        stable = formula.stable
        if resource_name == "patch"
          return true unless current_patch?(stable, version)
        elsif resource_name && stable && (resource_version = stable.resources[resource_name]&.version)
          return true if resource_version != version
        elsif excluded_versions_from_cleanup(formula).include?(version.to_s)
          return false
        elsif superseded_formula_version?(formula, version)
          return true
        end

        return true if scrub && !formula.latest_version_installed?

        Utils::Bottles.file_outdated?(formula, pathname)
      end

      sig { params(formula: Formula, version: Version).returns(T::Boolean) }
      def superseded_formula_version?(formula, version)
        current = formula.pkg_version.to_s
        (formula.latest_version_installed? && current != version) || current > version
      end

      sig { params(stable: T.nilable(SoftwareSpec), version: Version).returns(T::Boolean) }
      def current_patch?(stable, version)
        return false unless stable

        stable.patches.any? do |patch|
          patch.is_a?(ExternalPatch) && patch.resource.version == version
        end
      end

      sig { params(pathname: Pathname).returns(T.nilable([String, Version])) }
      def cached_formula_version(pathname)
        basename_str = pathname.basename.to_s

        version = basename_str[/\A.*(?:--.*?)*--(.*?)#{Regexp.escape(pathname.extname)}\Z/, 1]
        version ||= basename_str[/\A.*--?(.*?)#{Regexp.escape(pathname.extname)}\Z/, 1]

        return if version.blank?

        version = Version.new(version)

        formula_name = basename_str[/\A(.*?)(?:--.*?)*--?(?:#{Regexp.escape(version.to_s)})/, 1]
        return if formula_name.nil? || !valid_cache_formula_name?(formula_name)

        [formula_name, version]
      end

      sig { params(formula_name: String, version: Version, scrub: T::Boolean).returns(T::Boolean) }
      def stale_bottle_manifest?(formula_name, version, scrub)
        return false unless valid_cache_formula_name?(formula_name)

        formula = cached_formula(formula_name)
        return false if formula.blank?

        excluded = excluded_versions_from_cleanup(formula)
        return false if excluded.include?(version.to_s)

        # Not `sub!`: `version` keeps its rebuild for the comparison below.
        excluded_version = version.to_s.sub(/-\d+$/, "")
        return false if excluded.include?(excluded_version)

        # A manifest goes when its bottle does and not before, so that a cached
        # bottle can still be verified offline: with a scrub of a formula whose
        # latest version is not installed, once its version is superseded or,
        # if it is newer than the formula, once the latest version is installed.
        latest_version_installed = formula.latest_version_installed?
        return true if scrub && !latest_version_installed
        return latest_version_installed if (bottle = formula.bottle).blank?

        resource_version = bottle.resource.version
        return false unless resource_version

        current_version = GitHubPackages.version_rebuild(resource_version, bottle.rebuild)
        return version != current_version if latest_version_installed

        version < current_version
      end

      sig { params(pathname: Pathname, scrub: T::Boolean).returns(T::Boolean) }
      def stale_cask?(pathname, scrub)
        basename = pathname.basename.to_s
        return false unless (name = basename[/\A(.*?)--/, 1])

        cask = begin
          Cask::CaskLoader.load_from_name(name, warn: false)
        rescue Cask::CaskError
          nil
        end
        return false if cask.blank?
        return true unless pathname.exist?

        # Casks that only define a version inside OS-specific blocks have none on other systems.
        return true unless (version = cask.version)
        return true unless basename.match?(/\A#{Regexp.escape(name)}--#{Regexp.escape(version)}(?:\.|\z)/)
        return true if scrub && cask.installed_version != version
        return false unless version.latest?

        cleanup_threshold = (DateTime.now - CLEANUP_DEFAULT_DAYS).to_time
        pathname.mtime < cleanup_threshold && pathname.ctime < cleanup_threshold
      end

      sig { params(name: String).returns(T.nilable(Formula)) }
      def cached_formula(name)
        Formulary.from_rack(HOMEBREW_CELLAR/name, from_cache: true)
      rescue FormulaUnavailableError, TapFormulaAmbiguityError
        nil
      end
    end
  end
end
