# typed: strict
# frozen_string_literal: true

class CurlDownloadStrategy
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

  sig {
    overridable.params(url: String, resolved_url: String, timeout: T.nilable(T.any(Float, Integer)))
               .returns(T.nilable(SystemCommand::Result))
  }
  def _fetch(url:, resolved_url:, timeout:)
    ohai "Downloading from #{resolved_url}" if url != resolved_url

    ensure_no_insecure_redirect!(url:, resolved_url:)

    _curl_download resolved_url, temporary_path, timeout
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
