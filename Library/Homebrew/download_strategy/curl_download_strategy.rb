# typed: strict
# frozen_string_literal: true

require "extend/ENV/sensitive"
require "timeout"
require "utils/timer"

# Strategy for downloading files using `curl`.
#
# @api public
class CurlDownloadStrategy < AbstractFileDownloadStrategy
  include Utils::Curl

  # url, basename, time, file_size, content_type, is_redirection
  URLMetadata = T.type_alias { [String, String, T.nilable(Time), T.nilable(Integer), T.nilable(String), T::Boolean] }

  sig { returns(T::Array[String]) }
  attr_reader :mirrors

  # Formula `url` specs reach download strategies as arbitrary options.
  sig {
    params(
      url:        String,
      name:       String,
      version:    T.nilable(T.any(String, Version)),
      mirrors:    T::Array[String],
      cookies:    T.nilable(T::Hash[T.any(String, Symbol), String]),
      referer:    T.nilable(T.any(String, URI::Generic)),
      user:       T.nilable(String),
      user_agent: T.nilable(T.any(String, Symbol)),
      header:     T.nilable(String),
      headers:    T.nilable(T::Array[String]),
      meta:       T.anything,
    ).void
  }
  def initialize(url, name, version, mirrors: [], cookies: nil, referer: nil, user: nil, user_agent: nil,
                 header: nil, headers: nil, **meta)
    @try_partial = T.let(true, T::Boolean)
    @defer_filename = T.let(false, T::Boolean)
    @resolved_info_cache = T.let({}, T::Hash[String, URLMetadata])
    @expand_deferred_environment = T.let(false, T::Boolean)
    @mirrors = mirrors
    @file_size = T.let(nil, T.nilable(Integer))
    @last_modified = T.let(nil, T.nilable(Time))
    @fetch_end_time = T.let(nil, T.nilable(Time))

    # Merge `:header` with `:headers`.
    headers ||= []
    headers << header if header

    custom_user_agent = user_agent if user_agent != :default
    # Redirects can strip headers after the queue has keyed the download.
    use_download_headers = instance_of?(CurlDownloadStrategy) && url.start_with?("http://", "https://") &&
                           url.exclude?(EnvSensitive::DEFERRED_PLACEHOLDER_PREFIX) && mirrors.empty? &&
                           Homebrew::EnvConfig.artifact_domain.blank? &&
                           [headers, user, cookies, referer, custom_user_agent].none?(&:present?)
    @use_download_headers = T.let(use_download_headers, T::Boolean)
    super
  end

  sig { returns(T::Boolean) }
  def use_download_headers? = @use_download_headers

  sig { override.returns(Pathname) }
  def temporary_path
    return @temporary_path if @temporary_path
    return super unless use_download_headers?

    # Resume incomplete files named by earlier versions of brew.
    @temporary_path = if Dir.glob("#{cache_prefix}--*.incomplete").empty?
      Pathname("#{cache_prefix}.incomplete")
    else
      super
    end
  end

  sig { returns(T::Boolean) }
  def cache_empty?
    Dir.glob("#{cache_prefix}--*").empty?
  end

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

      @defer_filename = use_download_headers? && @cached_location.nil? && @resolved_info_cache.exclude?(url) &&
                        cache_empty? && !temporary_path.exist?
      urls = [url, *mirrors]

      if (domain = Homebrew::EnvConfig.artifact_domain)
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

        urls = if Homebrew::EnvConfig.artifact_domain_no_fallback?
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

        # Caller-supplied headers (e.g. tokens) are no longer valid after a
        # redirect to another origin, and `Authorization` after any redirect.
        if is_redirection
          if resolved_url && !same_origin?(url, resolved_url)
            meta.delete(:headers)
          else
            meta[:headers]&.delete_if { |header| header.match?(/\A\s*Authorization:/i) }
          end
        end

        # The cached location is no longer fresh if either:
        # - Last-Modified value is newer than the file's timestamp
        # - Content-Length value is different than the file's size
        if cached_location_valid && (!content_type.is_a?(String) || !content_type.start_with?("text/"))
          if last_modified && last_modified > cached_location.mtime
            ohai "Ignoring #{cached_location}",
                 "Cached modified time #{cached_location.mtime.iso8601} is before " \
                 "Last-Modified header: #{last_modified.iso8601}"
            cached_location_valid = false
          end
          if @file_size&.nonzero? && @file_size != cached_location.size
            ohai "Ignoring #{cached_location}",
                 "Cached size #{cached_location.size} differs from " \
                 "Content-Length header: #{@file_size}"
            cached_location_valid = false
          end
        end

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

  sig { override.returns(T.nilable(Integer)) }
  def total_size
    @file_size
  end

  sig { override.returns(T.nilable(Integer)) }
  def fetched_size
    if use_download_headers? && @cached_location.nil?
      size = File.size?(temporary_path)
      return size if size || cache_empty?
    end
    super
  end

  sig { override.void }
  def clear_cache
    super if !use_download_headers? || !cache_empty?
    rm_rf(temporary_path)
  end

  sig { params(timeout: T.nilable(T.any(Float, Integer))).returns([T.nilable(Time), Integer]) }
  def resolved_time_file_size(timeout: nil)
    _, _, time, file_size, = resolve_url_basename_time_file_size(url, timeout:)
    raise "Could not determine the file size of #{url}" if file_size.nil?

    [time, file_size]
  end

  sig { void }
  def allow_deferred_environment_expansion!
    @expand_deferred_environment = true
  end

  # Curl options to be always passed to curl,
  # with raw head calls (`curl --head`) or with actual `fetch`.
  sig { params(request_url: T.nilable(String)).returns(T::Array[String]) }
  def _curl_args(request_url = url)
    args = []

    args += ["-b", meta.fetch(:cookies).map { |k, v| "#{k}=#{v}" }.join(";")] if meta[:cookies]

    args += ["-e", meta.fetch(:referer)] if meta[:referer]

    if meta[:user] && request_url && same_origin?(request_url, url)
      args += ["--user", meta.fetch(:user)]
    end

    if meta.fetch(:headers, []).any? { |header| header.include?(EnvSensitive::DEFERRED_PLACEHOLDER_PREFIX) }
      args += ["--max-redirs", "0"]
    end

    args += expand_deferred_environment_args(meta.fetch(:headers, [])).flat_map { |h| ["--header", h.strip] }

    args
  end

  private

  sig { params(first_url: String, second_url: String).returns(T::Boolean) }
  def same_origin?(first_url, second_url)
    URI(first_url).normalize.select(:scheme, :host, :port) == URI(second_url).normalize.select(:scheme, :host, :port)
  end

  sig { params(timeout: T.nilable(T.any(Float, Integer))).returns([String, String]) }
  def resolved_url_and_basename(timeout: nil)
    timeout ||= Utils::Timer.remaining!(@fetch_end_time)
    resolved_url, basename, = resolve_url_basename_time_file_size(url, timeout:)
    [resolved_url, basename]
  end

  sig { overridable.params(url: String, timeout: T.nilable(T.any(Float, Integer))).returns(URLMetadata) }
  def resolve_url_basename_time_file_size(url, timeout: nil)
    return @resolved_info_cache.fetch(url) if @resolved_info_cache.include?(url)

    begin
      parsed_output = curl_headers(
        url.to_s, wanted_headers: @defer_filename ? [] : ["content-disposition"],
                  deadline:       (Time.now + timeout if timeout)
      )
    rescue ErrorDuringExecution
      return [url, parse_basename(url), nil, nil, nil, false]
    end

    responses = parsed_output.fetch(:responses)
    @defer_filename = false if responses.any? { |response| response.fetch(:headers).key?("content-disposition") }
    @resolved_info_cache[url] = parse_url_metadata(url, responses)
  end

  sig { params(url: String, responses: T::Array[T::Hash[Symbol, T.untyped]]).returns(URLMetadata) }
  def parse_url_metadata(url, responses)
    parsed_headers = responses.map { |r| r.fetch(:headers) }

    final_url = curl_response_follow_redirections(responses, url)

    content_disposition_parser = Mechanize::HTTP::ContentDispositionParser.new

    parse_content_disposition = lambda do |line|
      next unless (content_disposition = content_disposition_parser.parse(line.sub(/; *$/, ""), true))

      filename = nil

      if (filename_with_encoding = content_disposition.parameters["filename*"])
        encoding, encoded_filename = filename_with_encoding.split("''", 2)
        # If the `filename*` has incorrectly added double quotes, e.g.
        #   content-disposition: attachment; filename="myapp-1.2.3.pkg"; filename*=UTF-8''"myapp-1.2.3.pkg"
        # Then the encoded_filename will come back as the empty string, in which case we should fall back to the
        # `filename` parameter.
        if encoding.present? && encoded_filename.present?
          filename = URI.decode_www_form_component(encoded_filename).encode(encoding)
        end
      end

      filename = content_disposition.filename if filename.blank?
      next if filename.blank?

      # Servers may include '/' in their Content-Disposition filename header. Take only the basename of this, because:
      # - Unpacking code assumes this is a single file - not something living in a subdirectory.
      # - Directory traversal attacks are possible without limiting this to just the basename.
      File.basename(filename)
    end

    filenames = parsed_headers.flat_map do |headers|
      next [] unless (header = headers["content-disposition"])

      [*parse_content_disposition.call("Content-Disposition: #{header}")]
    end

    final_headers = parsed_headers.last || {}

    time = [*final_headers["last-modified"]].filter_map do |t|
      t.match?(/^\d+$/) ? Time.at(t.to_i) : Time.parse(t)
    rescue ArgumentError # When `Time.parse` gets a badly formatted date.
      nil
    end

    file_size = [*final_headers["content-length"]].last&.to_i

    # Fallback to content-range header if content-length is not available.
    # Content-Range format: "bytes start-end/total" or "bytes */total" or "bytes start-end/*"
    if file_size.nil? || file_size.zero?
      file_size = [*final_headers["content-range"]]
                  .filter_map { |range| Integer(range.split("/").last, 10, exception: false) }
                  .last
    end

    content_type = [*final_headers["content-type"]].last

    is_redirection = url != final_url
    basename = filenames.last || parse_basename(final_url, search_query: !is_redirection)

    [final_url, basename, time.last, file_size, content_type, is_redirection]
  end

  sig {
    overridable.params(url: String, resolved_url: String, timeout: T.nilable(T.any(Float, Integer)))
               .returns(T.nilable(SystemCommand::Result))
  }
  def _fetch(url:, resolved_url:, timeout:)
    ohai "Downloading from #{resolved_url}" if url != resolved_url

    ensure_no_insecure_redirect!(url:, resolved_url:)

    _curl_download resolved_url, temporary_path, timeout
  end

  sig { params(url: String, resolved_url: String).void }
  def ensure_no_insecure_redirect!(url:, resolved_url:)
    return unless insecure_redirect?(url:, resolved_url:)

    error_message = "HTTPS to HTTP redirect detected and `$HOMEBREW_NO_INSECURE_REDIRECT` is set."
    $stderr.puts error_message unless quiet?
    raise CurlDownloadStrategyError.new(url, error_message)
  end

  sig {
    params(resolved_url: String, to: T.any(Pathname, String), timeout: T.nilable(T.any(Float, Integer)))
      .returns(T.nilable(SystemCommand::Result))
  }
  def _curl_download(resolved_url, to, timeout)
    return curl_download(resolved_url, to:, try_partial: @try_partial, timeout:) unless @defer_filename

    Tempfile.create("brew-download-headers") do |headers|
      result = curl_download("--dump-header", headers.path, url, to:, try_partial: @try_partial, timeout:)
      metadata = parse_url_metadata(url, parse_curl_output(headers.read).fetch(:responses))
      @resolved_info_cache[url] = metadata
      _, _, @last_modified, @file_size, = metadata
      result
    end
  end

  sig { params(args: T::Array[String]).returns(T::Array[String]) }
  def expand_deferred_environment_args(args)
    return args unless @expand_deferred_environment

    # Variables the formula or cask actually named. A server can put a
    # placeholder in a `Location:` target, and expanding one it never declared
    # would send it a secret it was never given.
    declared = [url, *@mirrors, *meta.fetch(:headers, [])]
    placeholder_pattern = /#{Regexp.escape(EnvSensitive::DEFERRED_PLACEHOLDER_PREFIX)}\w+
                           #{Regexp.escape(EnvSensitive::DEFERRED_PLACEHOLDER_SUFFIX)}/xo

    with_context(deferred_environment_expansion: true) do
      args.map do |arg|
        next arg unless arg.include?(EnvSensitive::DEFERRED_PLACEHOLDER_PREFIX)

        undeclared = arg.gsub(placeholder_pattern) do |placeholder|
          if declared.any? { |value| value.include?(placeholder) }
            ""
          else
            placeholder
          end
        end
        next ENV.expand_deferred_environment(arg) if undeclared.exclude?(
          EnvSensitive::DEFERRED_PLACEHOLDER_PREFIX,
        )

        raise CurlDownloadStrategyError.new(
          url, "Refusing to expand a deferred secret the download did not declare."
        )
      end
    end
  end

  sig { returns(T.nilable(T.any(String, Symbol))) }
  def _curl_user_agent = meta[:user_agent]

  sig {
    override.params(
      args:              String,
      secrets:           T.any(String, T::Array[String]),
      print_stdout:      T.any(T::Boolean, Symbol),
      print_stderr:      T.any(T::Boolean, Symbol),
      debug:             T.nilable(T::Boolean),
      verbose:           T.nilable(T::Boolean),
      timeout:           T.nilable(T.any(Integer, Float)),
      use_homebrew_curl: T::Boolean,
      connect_timeout:   T.nilable(T.any(Integer, Float)),
      max_time:          T.nilable(T.any(Integer, Float)),
      retries:           T.nilable(Integer),
      retry_max_time:    T.nilable(T.any(Integer, Float)),
      show_error:        T.nilable(T::Boolean),
      cookies:           T.nilable(T::Hash[String, String]),
      header:            T.nilable(T.any(String, T::Array[String])),
      referer:           T.nilable(String),
      user_agent:        T.nilable(T.any(String, Symbol)),
    ).returns(SystemCommand::Result)
  }
  def curl_output(
    *args,
    secrets: [], print_stdout: false, print_stderr: false, debug: nil, verbose: nil, timeout: nil,
    use_homebrew_curl: false, connect_timeout: nil, max_time: nil, retries: Homebrew::EnvConfig.curl_retries.to_i,
    retry_max_time: nil, show_error: true, cookies: nil, header: nil, referer: nil, user_agent: nil
  )
    super(
      *_curl_args(args.last), *expand_deferred_environment_args(args),
      secrets:, print_stdout:, print_stderr:, debug:, verbose:, timeout:, use_homebrew_curl:, connect_timeout:,
      max_time:, retries:, retry_max_time:, show_error:, cookies:, header:, referer:,
      user_agent: user_agent || _curl_user_agent
    )
  end

  sig {
    override.params(
      args:              String,
      secrets:           T.any(String, T::Array[String]),
      print_stdout:      T.any(T::Boolean, Symbol),
      print_stderr:      T.any(T::Boolean, Symbol),
      debug:             T.nilable(T::Boolean),
      verbose:           T.nilable(T::Boolean),
      timeout:           T.nilable(T.any(Integer, Float)),
      use_homebrew_curl: T::Boolean,
      connect_timeout:   T.nilable(T.any(Integer, Float)),
      max_time:          T.nilable(T.any(Integer, Float)),
      retries:           T.nilable(Integer),
      retry_max_time:    T.nilable(T.any(Integer, Float)),
      show_error:        T.nilable(T::Boolean),
      cookies:           T.nilable(T::Hash[String, String]),
      header:            T.nilable(T.any(String, T::Array[String])),
      referer:           T.nilable(String),
      user_agent:        T.nilable(T.any(String, Symbol)),
    ).returns(SystemCommand::Result)
  }
  def curl(
    *args, secrets: [], print_stdout: true, print_stderr: command_output_options[:print_stderr], debug: nil,
    verbose: command_output_options[:verbose], timeout: nil, use_homebrew_curl: false, connect_timeout: nil,
    max_time: nil, retries: Homebrew::EnvConfig.curl_retries.to_i, retry_max_time: nil, show_error: true,
    cookies: nil, header: nil, referer: nil, user_agent: nil
  )
    super(
      *_curl_args(args.last), *expand_deferred_environment_args(args),
      # `print_stdout:` is accepted for the parent signature. Strategy output follows `quiet?`.
      secrets:, print_stdout: command_output_options[:print_stdout], print_stderr:, debug:, verbose:, timeout:,
      use_homebrew_curl:, connect_timeout: mirrors.empty? ? connect_timeout : 15, max_time:, retries:,
      retry_max_time:, show_error:, cookies:, header:, referer:, user_agent: user_agent || _curl_user_agent
    )
  end
end
