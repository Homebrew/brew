# typed: strict
# frozen_string_literal: true

require "downloadable"

module Homebrew
  module API
    class SourceDownloadStrategy < CurlDownloadStrategy
      sig { override.returns(Pathname) }
      def symlink_location
        cache/name
      end
    end

    class SourceDownload
      include Downloadable

      sig { returns(T.nilable(::Formula)) }
      attr_reader :formula

      # Build a download for a repository-relative path from the signed API metadata.
      sig {
        params(tap: String, git_head: String, path: String, checksum: Checksum, formula: T.nilable(::Formula))
          .returns(T.attached_class)
      }
      def self.for_path(tap:, git_head:, path:, checksum:, formula: nil)
        require "local_patch"

        unless LocalPatch.valid_path?(path)
          raise ArgumentError, "API source path must be a relative path within the repository."
        end

        path = Pathname(path).cleanpath
        new("https://raw.githubusercontent.com/#{tap}/#{git_head}/#{path}", checksum,
            formula:, cache: HOMEBREW_CACHE_API_SOURCE/"#{tap}/#{git_head}"/path.dirname)
      end

      sig {
        params(
          url:      String,
          checksum: T.nilable(Checksum),
          formula:  T.nilable(::Formula),
          mirrors:  T::Array[String],
          cache:    T.nilable(Pathname),
        ).void
      }
      def initialize(url, checksum, formula:, mirrors: [], cache: nil)
        super()
        @url = T.let(URL.new(url, using: API::SourceDownloadStrategy), URL)
        @checksum = checksum
        @formula = formula
        @mirrors = mirrors
        @cache = cache
      end

      sig { override.returns(API::SourceDownloadStrategy) }
      def downloader
        T.cast(super, API::SourceDownloadStrategy)
      end

      sig { override.returns(String) }
      def download_queue_type = "API Source"

      sig { override.returns(Pathname) }
      def cache
        @cache || super
      end

      sig { returns(Pathname) }
      def symlink_location
        downloader.symlink_location
      end

      # Verify cached source as well as newly downloaded files before loading them.
      sig { returns(Pathname) }
      def fetch_verified
        if symlink_location.exist? && symlink_location.symlink?
          verify_download_integrity(symlink_location)
        else
          fetch
        end
        symlink_location
      rescue ChecksumMismatchError
        # Remove the known-bad download so the next attempt fetches it again.
        clear_cache
        raise
      end

      sig { override.void }
      def clear_cache
        super
        symlink_location.unlink if symlink_location.symlink?
      end
    end
  end
end
