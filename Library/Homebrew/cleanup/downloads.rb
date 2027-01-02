# typed: strict
# frozen_string_literal: true

module Homebrew
  class Cleanup
    sig { returns(T::Array[{ path: Pathname, type: T.nilable(Symbol) }]) }
    def cache_files
      files = cache.directory? ? cache.children : []
      cask_cache = cache/"Cask"
      cask_files = cask_cache.directory? ? cask_cache.children : []
      api_internal = cache/"api/internal"
      api_package_files = if scrub? && api_internal.directory?
        current_api_package_basename = Homebrew::API::Internal.cached_packages_json_file_path.basename.to_s
        # Keep only the current OS's envelope and its sidecars and scrub the
        # rest, including orphaned sidecars and temp files.
        # Keep in sync with the previous-OS-version removal in cmd/update.sh.
        kept_basenames = [
          current_api_package_basename,
          "#{current_api_package_basename}.payload",
          "#{current_api_package_basename}.payload.index",
          "#{current_api_package_basename}.etag",
          "#{current_api_package_basename}.etag.url",
        ]
        api_internal.glob("packages.*.jws.json*").reject do |path|
          kept_basenames.include?(path.basename.to_s)
        end
      else
        []
      end
      api_resource_files = %w[cask formula].flat_map do |resource_type|
        directory = cache/"api"/resource_type
        directory.directory? ? directory.children : []
      end
      api_source_files = (cache/"api-source").glob("*/*/*/**/*").select { |path| path.file? || path.symlink? }
      artifact_cache = cache/"gh-actions-artifact"
      gh_actions_artifacts = artifact_cache.directory? ? artifact_cache.children : []

      cache_entries(files, type: nil) +
        cache_entries(cask_files, type: :cask) +
        cache_entries(api_package_files, type: :api_package) +
        cache_entries(api_resource_files, type: :api_package) +
        cache_entries(api_source_files, type: :api_source) +
        cache_entries(gh_actions_artifacts, type: :gh_actions_artifact)
    end

    sig { params(directory: Pathname).void }
    def cleanup_empty_api_source_directories(directory = cache/"api-source")
      return if dry_run?
      return unless directory.directory?

      directory.each_child do |child|
        next unless child.directory?

        cleanup_empty_api_source_directories(child)
        child.rmdir if child.empty?
      end
    end

    sig { void }
    def cleanup_unreferenced_downloads
      return unless (cache/"downloads").directory?

      downloads = (cache/"downloads").children

      referenced_downloads = cache_files.filter_map do |file|
        path = file[:path]
        next if dry_run? && @cleaned_up_paths.include?(path)

        resolved_path(path) if path.symlink?
      end

      (downloads - referenced_downloads).each do |download|
        if self.class.incomplete?(download)
          # A preview must not acquire a download lock.
          next if dry_run?

          begin
            DownloadLock.new(download).with_lock do
              cleanup_path(download) { download.unlink }
            end
          rescue OperationInProgressError
            # Skip incomplete downloads which are still in progress.
            next
          end
        elsif download.directory?
          cleanup_path(download) do
            FileUtils.rm_rf download
            # rm_rf can silently leave a directory behind. Allow a later retry.
            break if download.exist?
          end
        else
          cleanup_path(download) { download.unlink }
        end
      end
    end
  end
end
