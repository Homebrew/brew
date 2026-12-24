# typed: strict
# frozen_string_literal: true

module Homebrew
  class Cleanup
    class << self
      sig { params(pathname: Pathname).returns(T::Boolean) }
      def incomplete?(pathname)
        pathname.extname.end_with?(".incomplete")
      end

      sig { params(pathname: Pathname).returns(T::Boolean) }
      def nested_cache?(pathname)
        pathname.directory? && Homebrew::PackageManagerCache::DIRECTORIES.include?(pathname.basename.to_s)
      end

      sig { params(pathname: Pathname).returns(T::Boolean) }
      def content_addressed_cache?(pathname)
        pathname.directory? &&
          Homebrew::PackageManagerCache::CONTENT_ADDRESSED_DIRECTORIES.include?(pathname.basename.to_s)
      end

      sig { params(pathname: Pathname).returns(T::Boolean) }
      def go_cache_directory?(pathname)
        # Go makes its cache contents read-only to ensure cache integrity,
        # which makes sense but is something we need to undo for cleanup.
        pathname.directory? && %w[go_cache go_mod_cache].include?(pathname.basename.to_s)
      end

      sig { params(pathname: Pathname, days: T.nilable(Integer)).returns(T::Boolean) }
      def prune?(pathname, days)
        return false unless days
        return true if days.zero?
        return true if pathname.symlink? && !pathname.exist?

        days_ago = (DateTime.now - days).to_time
        pathname.mtime < days_ago && pathname.ctime < days_ago
      end

      sig {
        params(entry: { path: Pathname, type: T.nilable(Symbol) }, scrub: T::Boolean, warned: T::Set[String])
          .returns(T::Boolean)
      }
      def stale?(entry, scrub: false, warned: Set.new)
        pathname = entry[:path]
        return false unless resolved_path(pathname).file?

        case entry[:type]
        when :api_package
          scrub
        when :api_source
          stale_api_source?(pathname, scrub)
        when :cask
          stale_cask?(pathname, scrub)
        when :gh_actions_artifact
          scrub || prune?(pathname, GH_ACTIONS_ARTIFACT_CLEANUP_DAYS)
        else
          stale_formula?(pathname, scrub)
        end
      rescue Homebrew::UntrustedTapError => e
        opoo e.message if warned.add?(e.message)
        false
      end

      private

      sig { params(pathname: Pathname, scrub: T::Boolean).returns(T::Boolean) }
      def stale_api_source?(pathname, scrub)
        return true if scrub

        path_parts = pathname.each_filename.to_a
        api_source_index = path_parts.rindex("api-source")
        return false if api_source_index.nil?

        relative_path_parts = path_parts.drop(api_source_index + 1)
        return false if relative_path_parts.length < 4

        org = relative_path_parts.fetch(0)
        repo = relative_path_parts.fetch(1)
        git_head = relative_path_parts.fetch(2)
        type = relative_path_parts.fetch(3)
        basename = relative_path_parts.fetch(-1)
        return false unless basename.end_with?(".rb")
        # Cask sources are no longer downloaded, so any cached ones are stale.
        return true if type == "Cask"
        return false if type != "Formula"

        Formulary.factory("#{org}/#{repo}/#{File.basename(basename, ".rb")}").tap_git_head != git_head
      rescue FormulaUnavailableError
        true
      end
    end
  end
end
