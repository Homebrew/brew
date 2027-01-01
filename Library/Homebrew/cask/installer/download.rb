# typed: strict
# frozen_string_literal: true

module Cask
  class Installer
    sig { params(quiet: T.nilable(T::Boolean), timeout: T.nilable(T.any(Integer, Float))).void }
    def fetch(quiet: nil, timeout: nil)
      odebug "Cask::Installer#fetch"

      prelude

      download(quiet:, timeout:) unless @defer_fetch

      satisfy_cask_and_formula_dependencies
    end

    sig { void }
    def stage
      odebug "Cask::Installer#stage"

      Caskroom.ensure_caskroom_exists

      queued_staged_path = downloader.staged_path_from_download_queue
      queued_staged_marker = downloader.staged_path_from_download_queue_marker
      if @defer_fetch && queued_staged_marker.exist? && !@cask.staged_path.exist?
        @cask.staged_path.dirname.mkpath
        FileUtils.mv(queued_staged_path, @cask.staged_path)
        downloader.purge_staged_from_download_queue(command: @command)
      else
        downloader.purge_staged_from_download_queue(command: @command) if @defer_fetch
        extract_primary_container
        process_rename_operations
      end
      # Capture the extractor while staging so writing the receipt never triggers a download.
      @unpack_dependencies = T.let(Array(downloader.primary_container.retained_formula_dependency),
                                   T.nilable(T::Array[String]))
      save_caskfile
    rescue => e
      downloader.purge_staged_from_download_queue(command: @command) if @defer_fetch
      purge_versioned_files
      raise e
    end

    sig { returns(Download) }
    def downloader
      return @downloader if @downloader

      downloader = (if @cask.loaded_from_internal_api?
                      Homebrew::API::CaskDownload.download(
                        token:       @cask.token,
                        cask_struct: Homebrew::API::Internal.cask_struct(@cask.token),
                        languages:   @cask.config.languages,
                        require_sha: require_sha?,
                      )
      end) || Download.new(@cask, require_sha: require_sha?)
      @downloader = T.let(downloader, T.nilable(Download))
      downloader
    end

    sig { params(quiet: T.nilable(T::Boolean), timeout: T.nilable(T.any(Integer, Float))).returns(Pathname) }
    def download(quiet: nil, timeout: nil)
      # Store cask download path in cask to prevent multiple downloads in a row when checking if it's outdated
      @cask.download ||= downloader.fetch(quiet:, verify_download_integrity: @verify_download_integrity,
                                          timeout:)
    end

    # Run the installation checks before downloading a cask outside the shared queue.
    sig { void }
    def download_with_checks
      prelude
      download
    end

    sig { returns(UnpackStrategy) }
    def primary_container
      download(quiet: true) if @cask.download.nil?

      downloader.primary_container
    end

    sig { returns(ArtifactSet) }
    def artifacts
      @default_uninstall_artifacts || @cask.artifacts
    end

    sig { params(to: Pathname).void }
    def extract_primary_container(to: @cask.staged_path)
      download(quiet: true) if @cask.download.nil?

      downloader.extract_primary_container(to:, verbose: verbose?)
    end

    sig { params(target_dir: T.nilable(Pathname)).void }
    def process_rename_operations(target_dir: nil)
      downloader.process_rename_operations(target_dir: target_dir || @cask.staged_path)
    end

    sig { void }
    def purge_staged_download
      downloader.purge_staged_from_download_queue(command: @command) if @defer_fetch
    rescue => e
      opoo "Removing the pre-staged download of #{@cask.token} also failed: #{e.message}"
    end

    sig { void }
    def enqueue_downloads
      prelude
      @download_queue.enqueue(downloader)
    end
  end
end
