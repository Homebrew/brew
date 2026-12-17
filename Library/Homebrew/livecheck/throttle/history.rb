# typed: strict
# frozen_string_literal: true

module Homebrew
  module Livecheck
    module Throttle
      private

      sig { params(formula: Formula, current_version: Version).returns(T.nilable(String)) }
      def find_version_update_revision(formula, current_version)
        version_update_revision = T.let(nil, T.nilable(String))
        found_current_version = T.let(false, T::Boolean)

        formula_versions = FormulaVersions.new(formula)
        current_version = origin_stable_version(formula, formula_versions) || current_version

        formula_versions.rev_list("HEAD") do |revision, path|
          formula_versions.formula_at_revision(revision, path) do |historical_formula|
            historical_stable = historical_formula.stable
            next if historical_stable.blank?

            if historical_stable.version == current_version
              found_current_version = true
              version_update_revision = revision
            elsif found_current_version
              return version_update_revision
            end
          end
        rescue MacOSVersion::Error, LegacyDSLError
          break
        end

        version_update_revision
      end

      sig { params(formula: Formula, formula_versions: FormulaVersions).returns(T.nilable(Version)) }
      def origin_stable_version(formula, formula_versions)
        tap = formula.tap
        return if tap.nil?

        revision = Utils.popen_read(
          Utils::Git.git, "rev-parse", "origin/HEAD",
          chdir: tap.path
        ).chomp.presence
        return if revision.nil?

        relative_path = formula.path.relative_path_from(tap.path).to_s
        version = T.let(nil, T.nilable(Version))
        formula_versions.formula_at_revision(revision, relative_path) do |historical_formula|
          version = historical_formula.stable&.version
        end
        version
      rescue MacOSVersion::Error, LegacyDSLError
        nil
      end

      sig {
        params(formula_or_cask: T.any(Formula, Cask::Cask), tap: Tap).returns(T.nilable(Integer))
      }
      def formula_or_cask_last_commit_timestamp(formula_or_cask, tap)
        sourcefile = case formula_or_cask
        when Formula
          formula_or_cask.path
        when Cask::Cask
          formula_or_cask.sourcefile_path
        end
        return if sourcefile.nil?

        default_branch = Utils.popen_read(
          Utils::Git.git,
          "symbolic-ref",
          "refs/remotes/origin/HEAD",
          "--short",
          chdir: tap.path,
          err:   :close,
        ).chomp.presence

        # A detached checkout, as used for pull request CI, has no local branch,
        # so fall back to the remote-tracking ref and finally the current commit.
        refs = [
          default_branch,
          default_branch&.delete_prefix("origin/"),
          "origin/HEAD",
          "origin/main",
          "main",
          "HEAD",
        ].compact.uniq

        relative_sourcefile = sourcefile.relative_path_from(tap.path).to_s
        timestamp = refs.lazy.filter_map do |ref|
          Utils.popen_read(
            Utils::Git.git,
            "log",
            ref,
            "-1",
            "--format=%ct",
            "--",
            relative_sourcefile,
            chdir: tap.path,
            err:   :close,
          ).chomp.presence
        end.first
        return if timestamp.nil?

        Integer(timestamp, exception: false)
      rescue ArgumentError
        nil
      end

      sig { params(repository_path: Pathname, revision: String).returns(T.nilable(Integer)) }
      def timestamp_for_revision(repository_path, revision)
        timestamp = Utils.popen_read(
          Utils::Git.git,
          "show",
          "-s",
          "--format=%ct",
          revision,
          chdir: repository_path,
        ).chomp.presence
        return if timestamp.nil?

        Integer(timestamp, exception: false)
      rescue ArgumentError
        nil
      end
    end
  end
end
