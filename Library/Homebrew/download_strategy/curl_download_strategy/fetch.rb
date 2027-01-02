# typed: strict
# frozen_string_literal: true

class CurlDownloadStrategy
  # Download and cache the file at {#cached_location}.
  #
  # @api public
  sig { override.params(timeout: T.nilable(T.any(Float, Integer))).void }
  def fetch(timeout: nil)
    @fetch_end_time = Time.now + timeout if timeout

    download_lock = DownloadLock.new(temporary_path)
    # The temporary path can differ between downloads of the same URL.
    url_lock = DownloadLock.new(cache_prefix)
    begin
      download_lock.lock_or_wait(quiet: quiet?, timeout: Utils::Timer.remaining!(@fetch_end_time))
      begin
        url_lock.lock_or_wait(quiet: quiet?, timeout: Utils::Timer.remaining!(@fetch_end_time))
      rescue OperationInProgressError
        # A slow download with another temporary path should not fail this one.
      end

      @defer_filename = defer_filename?
      urls = download_urls

      begin
        url = urls.shift
        raise "No URLs left to download #{name} from" if url.nil?

        ohai "Downloading #{url}"

        cached_location_valid = !@defer_filename && cached_location.exist?

        resolved_url, _, last_modified, @file_size, content_type, is_redirection = begin
          resolve_url_basename_time_file_size(url, timeout: Utils::Timer.remaining!(@fetch_end_time))
        rescue ErrorDuringExecution
          raise unless cached_location_valid
        end
        @last_modified = last_modified

        strip_redirect_headers(url, resolved_url) if is_redirection

        cached_location_valid &&= cached_download_fresh?(last_modified, content_type)

        download_unless_cached(url, resolved_url, cached_location_valid:)

        create_symlink_to_cached_download(cached_location)
      rescue CurlDownloadStrategyError
        raise if urls.empty?

        puts "Trying a mirror..."
        retry
      end
    ensure
      url_lock.unlock(unlink: true)
      download_lock.unlock(unlink: true)
    end
  rescue Timeout::Error => e
    raise Timeout::Error, "Timed out downloading #{self.url}: #{e}"
  ensure
    @resolved_info_cache.delete(self.url) if @defer_filename && !@cached_location&.exist?
    @fetch_end_time = nil
    @defer_filename = false
  end

  private

  sig { params(url: String, resolved_url: T.nilable(String), cached_location_valid: T::Boolean).void }
  def download_unless_cached(url, resolved_url, cached_location_valid:)
    if cached_location_valid
      puts "Already downloaded: #{cached_location}"
    else
      raise "Could not resolve #{url}" if resolved_url.nil?

      begin
        _fetch(url:, resolved_url:, timeout: Utils::Timer.remaining!(@fetch_end_time))
      rescue ErrorDuringExecution => e
        clean_stderr = strip_progress_bar(Tty.collapse_carriage_returns(e.stderr)).strip
        raise CurlDownloadStrategyError.new(url, clean_stderr)
      end
      cached_location.dirname.mkpath
      temporary_path.rename(cached_location.to_s)
    end
  end

  sig { returns(T::Boolean) }
  def defer_filename?
    use_download_headers? && @cached_location.nil? && @resolved_info_cache.exclude?(url) &&
      cache_empty? && !temporary_path.exist?
  end

  sig { params(url: String, resolved_url: T.nilable(String)).void }
  def strip_redirect_headers(url, resolved_url)
    # Caller-supplied headers (e.g. tokens) are no longer valid after a
    # redirect to another origin, and `Authorization` after any redirect.
    if resolved_url && !same_origin?(url, resolved_url)
      meta.delete(:headers)
    else
      meta[:headers]&.delete_if { |header| header.match?(/\A\s*Authorization:/i) }
    end
  end

  sig { params(last_modified: T.nilable(Time), content_type: T.nilable(String)).returns(T::Boolean) }
  def cached_download_fresh?(last_modified, content_type)
    return true if content_type&.start_with?("text/")

    # The cached location is no longer fresh if either:
    # - Last-Modified value is newer than the file's timestamp
    # - Content-Length value is different than the file's size
    fresh = true
    if last_modified && last_modified > (mtime = cached_location.mtime)
      ohai "Ignoring #{cached_location}",
           "Cached modified time #{mtime.iso8601} is before " \
           "Last-Modified header: #{last_modified.iso8601}"
      fresh = false
    end
    if @file_size&.nonzero? && @file_size != (size = cached_location.size)
      ohai "Ignoring #{cached_location}",
           "Cached size #{size} differs from " \
           "Content-Length header: #{@file_size}"
      fresh = false
    end
    fresh
  end

  sig { returns(T::Array[String]) }
  def download_urls
    urls = [url, *mirrors]

    domain = Homebrew::EnvConfig.artifact_domain
    return urls unless domain

    domain = domain.chomp("/")
    # If the artifact domain already contains the Docker Registry API's
    # `/v2/` path (e.g. an OCI registry proxying ghcr.io under a repository
    # prefix: https://mirror.example.com/v2/ghcr-io), skip the `v2/` from
    # the original URL rather than producing a duplicate `/v2/`.
    # Keep this in sync with the portable-ruby URL handling in
    # Library/Homebrew/cmd/vendor-install.sh.
    domain_contains_v2 = %r{\Ahttps?://[^/]+/v2(?:/|\z)}.match?(domain)

    artifact_urls = urls.map do |u|
      if domain_contains_v2
        u.sub(%r{^https?://#{GitHubPackages::URL_DOMAIN}/v2/}o, "#{domain}/")
      else
        u.sub(%r{^https?://#{GitHubPackages::URL_DOMAIN}/}o, "#{domain}/")
      end
    end

    if Homebrew::EnvConfig.artifact_domain_no_fallback?
      artifact_urls
    else
      # Interleave: try artifact domain first, then original for each URL that was rewritten.
      combined = []
      artifact_urls.zip(urls).each do |artifact_url, original_url|
        combined << artifact_url
        combined << original_url if original_url != artifact_url
      end
      combined
    end
  end
end
