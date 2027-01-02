# typed: strict
# frozen_string_literal: true

class Bottle
  sig { void }
  def stage
    with_corrupt_download_retry do
      with_verified_snapshot(cached_download) do |snapshot|
        extract_snapshot(snapshot, cellar: Pathname.pwd, verbose: verbose? && !downloader.quiet?)
      end
    end
  rescue ChecksumMismatchError
    # The retry's fresh download can itself fail verification, raising from
    # inside the rescue clause above: remove the known-bad download so the
    # next attempt fetches it again.
    clear_cache
    raise
  end

  sig { params(timeout: T.nilable(T.any(Integer, Float)), quiet: T::Boolean).void }
  def fetch_tab(timeout: nil, quiet: false)
    return unless (resource = github_packages_manifest_resource)

    begin
      # `$HOMEBREW_BOTTLE_DOMAIN` fallback is configured on the resource below.
      resource.fetch(timeout:, quiet:)
    rescue Resource::BottleManifest::Error, ChecksumMismatchError => e
      # Unlike invalid metadata, a manifest with the wrong checksum never
      # stays cached after the retry, as later reads would not check it.
      resource.clear_cache if !@fetch_tab_retried || e.is_a?(ChecksumMismatchError)
      raise if @fetch_tab_retried

      @fetch_tab_retried = true
      retry
    end
  end

  sig { override.returns(Pathname) }
  def staged_path_from_download_queue
    bottle_filename = filename
    HOMEBREW_TEMP_CELLAR/"#{bottle_filename.name}--#{checksum}"/bottle_filename.version.to_s
  end

  sig { returns(Pathname) }
  def staged_path_from_download_queue_marker
    Pathname("#{staged_path_from_download_queue}.poured")
  end

  sig { override.params(_download: Pathname, pour: T::Boolean).returns(T::Boolean) }
  def stage_from_download_queue?(_download, pour:)
    pour
  end

  sig { override.params(download: Pathname, pour: T::Boolean).void }
  def stage_from_download_queue(download, pour:)
    return unless pour

    bottle_tmp_keg = staged_path_from_download_queue

    # Stay quiet on the retry: the download queue is redrawing its own
    # progress lines while this runs in a worker thread.
    with_corrupt_download_retry(quiet: true) do
      # Never reuse a marker or keg already here: sandboxed build and
      # postinstall steps may have written them.
      purge_staged_from_download_queue

      with_verified_snapshot(download) do |snapshot|
        extract_snapshot(snapshot, cellar: HOMEBREW_TEMP_CELLAR, destination: bottle_tmp_keg)
      end

      # Create a separate file to mark a completed extraction. This avoids
      # a potential race condition if a user interrupts the install.
      # We use a symlink to easily check that both this extra status file
      # and the real extracted directory exist via `Pathname#exist?`.
      FileUtils.ln_s(bottle_tmp_keg, staged_path_from_download_queue_marker)
    # Catch any exception type here to clean up partial queued extractions.
    rescue Exception # rubocop:disable Lint/RescueException
      Utils::Interrupts.ignore { purge_staged_from_download_queue }
      raise
    end
  end

  # Whether the download queue left a keg here that `pour` may move into the
  # Cellar: the marker must point at the expected keg and the keg must be a
  # real directory, so entries planted by other processes are ignored.
  sig { returns(T::Boolean) }
  def staged_from_download_queue?
    marker = staged_path_from_download_queue_marker
    keg = staged_path_from_download_queue
    marker.symlink? && marker.readlink == keg && !keg.symlink? && keg.directory?
  end

  sig { void }
  def purge_staged_from_download_queue
    keg = staged_path_from_download_queue
    FileUtils.rm_rf([staged_path_from_download_queue_marker, keg])
    Utils::Path.rmdir_if_possible(keg.parent)
  end

  # Verify a private copy of the download and hand it to the block, so the
  # bytes extracted are the bytes verified even if the cached download is
  # changed underneath by a process with write access to the cache.
  sig { params(download: Pathname, _block: T.proc.params(snapshot: Pathname).void).void }
  def with_verified_snapshot(download, &_block)
    HOMEBREW_TEMP_CELLAR.mkpath
    Mktemp.new("verify", parent: HOMEBREW_TEMP_CELLAR).run(chdir: false) do |mktemp|
      directory = mktemp.tmpdir
      raise "Failed to create a temporary directory to verify #{download}" if directory.nil?

      snapshot = directory/download.basename
      FileUtils.copy_file(download, snapshot)
      verify_download_integrity(snapshot)
      yield snapshot
    end
  end

  sig { params(snapshot: Pathname, cellar: Pathname, destination: T.nilable(Pathname), verbose: T::Boolean).void }
  def extract_snapshot(snapshot, cellar:, destination: nil, verbose: false)
    staging = snapshot.dirname/"unpacked"
    UnpackStrategy.detect(snapshot, prioritize_extension: true, temporary_directory: snapshot.dirname)
                  .extract_for_nesting(to: staging, basename: downloader.basename, verbose:,
                                       prioritize_extension: true)
    bottle_filename = filename
    rack = staging/bottle_filename.name
    keg = rack/bottle_filename.version.to_s
    if staging.children != [rack] || !rack.directory? || rack.symlink? ||
       rack.children != [keg] || !keg.directory? || keg.symlink?
      raise "Unexpected bottle contents: #{downloader.basename}"
    end

    destination ||= cellar/bottle_filename.name/bottle_filename.version.to_s
    # Publication runs in the parent, outside the extraction sandbox.
    Utils::Path.ensure_child_of!(cellar, destination,
                                 message: "Bottle destination escapes the Cellar: #{destination}")
    raise "Bottle destination already exists: #{destination}" if destination.exist? || destination.symlink?

    destination.dirname.mkpath
    FileUtils.mv(keg, destination)
  end
end
