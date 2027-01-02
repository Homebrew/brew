# typed: strict
# frozen_string_literal: true

require "api/download"

module Homebrew
  module API
    sig {
      params(
        endpoint:       String,
        target:         Pathname,
        stale_seconds:  T.nilable(Integer),
        download_queue: DownloadQueueType,
        enqueue:        T::Boolean,
      ).returns([T.any(T::Array[T.untyped], T::Hash[String, T.untyped]), T::Boolean])
    }
    def self.fetch_json_api_file(endpoint, target: HOMEBREW_CACHE_API/endpoint,
                                 stale_seconds: nil, download_queue: nil,
                                 enqueue: false)
      # Lazy-load dependency.
      require "development_tools"

      retry_count = 0
      url = "#{Homebrew::EnvConfig.api_domain}/#{endpoint}"
      primary_url = url

      read_only_cache = read_only_cache?(target)

      insecure_download = DevelopmentTools.ca_file_substitution_required? ||
                          DevelopmentTools.curl_substitution_required?
      jws = endpoint.end_with?(".jws.json")
      if enqueue
        enqueue_json_download(endpoint, target:, stale_seconds:, download_queue:)
        return [{}, false]
      end

      skip_download = skip_download?(target:, stale_seconds:)

      begin
        unless skip_download
          require "lock_file"
          # cmd/update.sh takes the same lock before replacing the body and validators.
          download_lock ||= DownloadLock.new(target)
          download_lock.lock_or_wait(quiet: Context.current.quiet?)
          skip_download = skip_download?(target:, stale_seconds:)
        end
        url, skip_download, download_succeeded = refresh_json_api_file(
          url, target, endpoint:, primary_url:, insecure_download:, skip_download:, retry_count:
        )

        payload_data = cached_jws_payload(target) if jws && !download_succeeded
        return [payload_data, !skip_download] if payload_data

        # Stat before reading: fingerprinting a concurrently-replaced file
        # against these bytes would poison the payload cache.
        source_stat = target.stat
        # Can use `target.read` again when/if https://github.com/sorbet/sorbet/pull/8999 is merged/released.
        json_data = JSON.parse(File.read(target, encoding: Encoding::UTF_8), freeze: true)
      rescue JSON::ParserError
        odie "Cannot refresh invalid API cache file #{target.to_s.dump} as root." if read_only_cache

        target.unlink
        retry_count += 1
        skip_download = false
        if retry_count > Homebrew::EnvConfig.curl_retries.to_i
          odie "Could not read valid JSON from #{url}."
        end

        retry
      end

      if jws
        success, data = verify_and_parse_jws(json_data)
        report_invalid_jws(target, url, data.to_s, read_only_cache:) unless success
        # Skip on insecure downloads: their pinned 1970 mtime would make the
        # source fingerprint ambiguous (and they always re-download anyway).
        unless insecure_download
          write_jws_payload_cache(target, json_data, source_stat:)
          write_jws_payload_index_cache(target, json_data, parsed: data, source_stat:)
        end
        json_data = data
      end
      [json_data, !skip_download]
    ensure
      download_lock&.unlock
    end

    sig { params(target: Pathname, url: String, data: String, read_only_cache: T::Boolean).void }
    private_class_method def self.report_invalid_jws(target, url, data, read_only_cache:)
      target.unlink unless read_only_cache
      odie <<~EOS
        Failed to verify the data (#{data}) from:
          #{url}
        This may be a man-in-the-middle (MITM) attack. Run `brew update` and try again.
      EOS
    end

    sig {
      params(endpoint: String, target: Pathname, stale_seconds: T.nilable(Integer), download_queue: DownloadQueueType)
        .void
    }
    private_class_method def self.enqueue_json_download(endpoint, target:, stale_seconds:, download_queue:)
      return if skip_download?(target:, stale_seconds:)

      require "download_queue"
      require "api/json_download"
      download_queue ||= Homebrew::DownloadQueue.default
      download = Homebrew::API::JSONDownload.new(endpoint, target:, stale_seconds:)
      download_queue.enqueue(download)
    end

    sig { params(target: Pathname).returns(T::Boolean) }
    private_class_method def self.read_only_cache?(target)
      return false unless Homebrew.running_as_root_but_not_owned_by_root?
      return true if target.size?

      require "shellwords"

      brew = HOMEBREW_BREW_FILE.to_s.shellescape
      odie <<~EOS
        Root cannot download the missing API cache file #{target.to_s.dump}.
        For system services, populate the Homebrew owner's private cache and retry.
          #{brew} as-brew-user info
          sudo HOMEBREW_CACHE="$(#{brew} as-brew-user --cache)" #{brew} services ...
      EOS
    end

    sig {
      params(url: String, target: Pathname, endpoint: String, primary_url: String, insecure_download: T::Boolean,
             skip_download: T::Boolean, retry_count: Integer)
        .returns([String, T::Boolean, T::Boolean])
    }
    def self.refresh_json_api_file(url, target, endpoint:, primary_url:, insecure_download:, skip_download:,
                                   retry_count:)
      default_url = "#{HOMEBREW_API_DEFAULT_DOMAIN}/#{endpoint}"
      download_succeeded = T.let(false, T::Boolean)
      begin
        download_succeeded = download_json_api_file(url, target, endpoint:, primary_url:, insecure_download:,
                                                   skip_download:)
      rescue ErrorDuringExecution
        if url == default_url
          raise unless target.size?
        elsif retry_count.zero? || !target.size?
          # Fall back to the default API domain and try again
          # This block will be executed only once, because we set `url` to `default_url`
          url = default_url
          target.unlink if target.exist? && target.empty?
          skip_download = false

          retry
        end

        opoo "#{target.basename}: update failed, falling back to cached version."
      end

      # Only refresh the cache mtime after a successful curl revalidation/download.
      # Touching after a failed download would mark a stale cache as fresh and
      # cause `skip_download?` to short-circuit subsequent retries until cleanup.
      if download_succeeded
        mtime = if insecure_download
          Time.new(1970, 1, 1)
        else
          Time.now
        end
        FileUtils.touch(target, mtime:)
      end
      [url, skip_download, download_succeeded]
    end
    private_class_method :refresh_json_api_file
  end
end
