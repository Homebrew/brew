# typed: strict
# frozen_string_literal: true

class Bottle
  sig {
    override.params(
      verify_download_integrity: T::Boolean,
      timeout:                   T.nilable(T.any(Integer, Float)),
      quiet:                     T::Boolean,
    ).returns(Pathname)
  }
  def fetch(verify_download_integrity: true, timeout: nil, quiet: false)
    resource.fetch(verify_download_integrity:, timeout:, quiet:)
  rescue DownloadError
    # Use the default bottle domain as a fallback mirror
    raise unless @resource.url&.start_with?(Homebrew::EnvConfig.bottle_domain)
    raise unless Homebrew::EnvConfig.bottle_domain_custom?

    opoo "Bottle missing, falling back to the default domain..."
    root_url(HOMEBREW_BOTTLE_DEFAULT_DOMAIN)
    @github_packages_manifest_resource = @github_packages_platform_manifest_resource = nil
    fetch_tab
    retry
  end

  # Only reuse an immutable GitHub Packages blob after checking its contents.
  sig { override.returns(T::Boolean) }
  def downloaded_and_valid?
    return false unless cached_download.file?

    resource_checksum = resource.checksum
    return false if resource_checksum.nil?

    downloader = resource.downloader
    return false unless downloader.is_a?(CurlGitHubPackagesDownloadStrategy)
    return false unless downloader.immutable_bottle_blob?

    return false if downloader.bottle_blob_sha256 != resource_checksum.hexdigest

    verify_download_integrity(cached_download)
    true
  rescue ChecksumMismatchError
    resource.clear_cache
    false
  end

  # Callers verify the cached download before consuming it. On failure, discard
  # the cached file only when it is genuinely corrupt and retry once with a
  # fresh download; a file that matches its checksum is kept and the original
  # error re-raised.
  sig { params(quiet: T::Boolean, _block: T.proc.void).void }
  def with_corrupt_download_retry(quiet: false, &_block)
    yield
  rescue => e
    # A checksum mismatch has already hashed the file and proven it
    # corrupt; only other failures, e.g. during extraction, need a fresh
    # hash to decide whether the file can be kept.
    discard_corrupt_cached_download(known_corrupt: e.is_a?(ChecksumMismatchError))
    raise if cached_download.exist?

    downloading!
    fetch(quiet:)
    extracting!
    yield
  end

  sig { params(known_corrupt: T::Boolean).void }
  def discard_corrupt_cached_download(known_corrupt: false)
    expected_checksum = resource.checksum
    return if expected_checksum.nil?
    return unless cached_download.file?

    unless known_corrupt
      # The remembered digest cannot be trusted here: the failed extraction
      # may mean the file was corrupted in place without changing the
      # metadata that keys the digest cache, so forget it and hash afresh.
      verification_cache = Downloadable.verification_cache
      verification_cache.invalidate!(cached_download)
      return if verification_cache.sha256(cached_download) == expected_checksum.hexdigest
    end

    opoo "Removing corrupt cached download: #{cached_download.basename}"
    clear_cache
  end

  sig { override.returns(T.nilable(Integer)) }
  def total_size
    bottle_size || super
  end

  sig { override.void }
  def clear_cache
    @resource.clear_cache
    github_packages_manifest_resource&.clear_cache
    @fetch_tab_retried = false
  end

  sig { returns(T.nilable(Resource::BottleManifest)) }
  def github_packages_manifest_resource
    # `$HOMEBREW_BOTTLE_DOMAIN` may be a legacy flat-file mirror, so its
    # bottle resource does not necessarily use the GitHub Packages strategy.
    return if @resource.download_strategy != CurlGitHubPackagesDownloadStrategy && !custom_bottle_domain?

    # The JSON API supplies the digest of this bottle's own manifest; a
    # bottle block can only supply that of the index listing every bottle.
    @github_packages_manifest_resource ||= if (manifest_checksum = @manifest_checksum)
      manifest_resource(manifest_checksum.hexdigest, GitHubPackages::MANIFEST_MEDIA_TYPE)
    else
      manifest_resource(@spec.manifest_sha256, GitHubPackages::INDEX_MEDIA_TYPE)
    end
  end

  # The manifest of this bottle alone, which holds its attestation bundle. A
  # bottle whose digest did not come from the JSON API finds it in its
  # downloaded index.
  sig { returns(T.nilable(Resource::BottleManifest)) }
  def github_packages_platform_manifest_resource
    index = github_packages_manifest_resource
    return index if index.nil? || @manifest_checksum
    return unless index.downloaded?

    @github_packages_platform_manifest_resource ||= manifest_resource(
      index.platform_manifest_sha256s.fetch([index.image_ref(tag), resource.checksum&.hexdigest.to_s]) do
        raise Resource::BottleManifest::Error, "Couldn't find manifest matching bottle checksum."
      end,
      GitHubPackages::MANIFEST_MEDIA_TYPE,
      listed_by_index: true,
    )
  end

  # The Sigstore bundle published in this bottle's own manifest, once that is downloaded.
  sig { returns(T.nilable(String)) }
  def attestation_bundle
    manifest = github_packages_platform_manifest_resource
    manifest.attestation_bundle if manifest&.downloaded?
  end

  sig { override.returns(String) }
  def download_queue_type = "Bottle"

  sig { override.returns(String) }
  def download_queue_name = "#{name} (#{resource.version})"
end
