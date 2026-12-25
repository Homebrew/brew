# typed: strict
# frozen_string_literal: true

module Downloadable
  sig(:final) { returns(T::Boolean) }
  def downloaded?
    cached_download_if_available&.exist? == true
  end

  sig { overridable.returns(T::Boolean) }
  def downloaded_and_valid?
    download = cached_download_if_available
    return false if !download&.file? || checksum.blank?

    with_context(quiet: true) { verify_download_integrity(download) }
    true
  rescue ChecksumMismatchError
    false
  end

  sig { overridable.returns(Pathname) }
  def cached_download
    downloader.cached_location
  end

  sig { overridable.void }
  def clear_cache
    downloader.clear_cache
  end

  # Total bytes downloaded if available.
  sig { overridable.returns(T.nilable(Integer)) }
  def fetched_size
    downloader.fetched_size
  end

  # Total download size if available.
  sig { overridable.returns(T.nilable(Integer)) }
  def total_size
    @total_size ||= T.let(downloader.total_size, T.nilable(Integer))
  end

  sig { overridable.returns(T::Class[AbstractDownloadStrategy]) }
  def download_strategy
    @download_strategy ||= begin
      url = determine_url
      raise ArgumentError, "attempted to use a `Downloadable` without a URL!" if url.nil?

      url.download_strategy
    end
  end

  sig { overridable.returns(AbstractDownloadStrategy) }
  def downloader
    @downloader ||= begin
      primary_url, *mirrors = determine_url_mirrors
      url = determine_url
      raise ArgumentError, "attempted to use a `Downloadable` without a URL!" if url.nil? || primary_url.blank?

      download_strategy.new(primary_url, download_name, version,
                            mirrors:, cache:, **url.specs).tap do |downloader|
        if downloader.is_a?(CurlDownloadStrategy) &&
           AbstractDownloadStrategy.expand_deferred_environment_for?(downloader)
          downloader.allow_deferred_environment_expansion!
        end
      end
    end
  end

  sig {
    overridable.params(
      verify_download_integrity: T::Boolean,
      timeout:                   T.nilable(T.any(Integer, Float)),
      quiet:                     T::Boolean,
    ).returns(Pathname)
  }
  def fetch(verify_download_integrity: true, timeout: nil, quiet: false)
    downloading!

    cache.mkpath

    begin
      downloader.quiet! if quiet
      downloader.fetch(timeout:)
    rescue ErrorDuringExecution, CurlDownloadStrategyError => e
      raise DownloadError.new(self, e)
    end

    downloaded!

    download = cached_download
    verify_download_integrity(download) if verify_download_integrity
    download
  end

  sig { overridable.params(filename: Pathname).void }
  def verify_download_integrity(filename)
    verifying!

    if filename.file?
      Downloadable.verification_cache.verify(filename, checksum)
      verified!
    end
  rescue ChecksumMissingError
    return if silence_checksum_missing_error?

    opoo <<~EOS
      Cannot verify integrity of '#{filename.basename}'.
      No checksum was provided.
      For your reference, the checksum is:
        sha256 "#{Downloadable.verification_cache.sha256(filename)}"
    EOS
  end

  private

  sig { returns(T.nilable(Pathname)) }
  def cached_download_if_available
    strategy = @downloader
    return if strategy.is_a?(CurlDownloadStrategy) && strategy.use_download_headers? && strategy.cache_empty?

    cached_download
  end
  sig { overridable.returns(T::Boolean) }
  def silence_checksum_missing_error?
    false
  end
end
