# typed: strict
# frozen_string_literal: true

module Utils
  module Curl
    # Keep environment options in sync with setup_curl_args in utils/curl.sh.
    sig {
      params(
        extra_args:        String,
        connect_timeout:   T.nilable(T.any(Integer, Float)),
        max_time:          T.nilable(T.any(Integer, Float)),
        retries:           T.nilable(Integer),
        retry_max_time:    T.nilable(T.any(Integer, Float)),
        show_output:       T.nilable(T::Boolean),
        show_error:        T.nilable(T::Boolean),
        cookies:           T.nilable(T::Hash[String, String]),
        header:            T.nilable(T.any(String, T::Array[String])),
        referer:           T.nilable(String),
        user_agent:        T.nilable(T.any(String, Symbol)),
        use_homebrew_curl: T::Boolean,
      ).returns(T::Array[String])
    }
    module_function def curl_args(
      *extra_args,
      connect_timeout: nil,
      max_time: nil,
      retries: Homebrew::EnvConfig.curl_retries.to_i,
      retry_max_time: nil,
      show_output: false,
      show_error: true,
      cookies: nil,
      header: nil,
      referer: nil,
      user_agent: nil,
      use_homebrew_curl: false
    )
      args = T.let(curl_config_args, T::Array[T.any(String, Integer, Float)])

      args << "--cookie" << if cookies
        cookies.map { |k, v| "#{k}=#{v}" }.join(";")
      else
        # Echo any cookies received on a redirect
        File::NULL
      end

      args << "--globoff"

      args << "--show-error" if show_error

      args << "--user-agent" << curl_user_agent(user_agent) if user_agent != :curl

      args << "--header" << "Accept-Language: en"
      case header
      when String
        args << "--header" << header
      when Array
        header.each { |h| args << "--header" << h.strip }
      end

      args.concat(curl_output_args) if show_output != true

      args << "--connect-timeout" << connect_timeout.round(3) if connect_timeout.present?
      args << "--max-time" << max_time.round(3) if max_time.present?

      args.concat(curl_retry_args(retries, use_homebrew_curl:))

      args << "--retry-max-time" << retry_max_time.round if retry_max_time.present?

      args << "--referer" << referer if referer.present?

      (args + extra_args).map(&:to_s)
    end

    sig { params(retries: T.nilable(Integer), use_homebrew_curl: T::Boolean).returns(T::Array[String]) }
    module_function def curl_retry_args(retries, use_homebrew_curl:)
      # A non-positive integer (e.g. 0) or `nil` will omit this argument. With `--retry` set, even by a curlrc,
      # curl 8.14 returns success for a failed transfer it never retried, so pass it `--retry 0` unless `nil`
      # skips this check for a version probe: https://github.com/curl/curl/issues/17554
      # A missing Homebrew curl fails before any transfer, so its version doesn't matter.
      return [] unless retries

      if (!use_homebrew_curl || HOMEBREW_BREWED_CURL_PATH.exist?) &&
         curl_version(use_homebrew_curl:).major_minor == Version.new(HOMEBREW_CURL_RETRY_BUG_VERSION)
        %w[--retry 0]
      elsif retries.positive?
        ["--retry", retries.to_s]
      else
        []
      end
    end
    private_class_method :curl_retry_args

    sig { returns(T::Array[String]) }
    module_function def curl_output_args
      args = ["--fail"]
      args << "--progress-bar" unless Context.current.verbose?
      args << "--verbose" if Homebrew::EnvConfig.curl_verbose?
      args << "--silent" if !$stdout.tty? || Context.current.quiet?
      args
    end
    private_class_method :curl_output_args

    sig { returns(T::Array[String]) }
    module_function def curl_config_args
      # Personal curl defaults can change downloads or the output Homebrew parses.
      # --disable must be first to ignore them, even when the shim adds certificate options.
      curlrc = Homebrew::EnvConfig.curlrc
      if curlrc&.start_with?("/")
        # Load only the explicit config; --config alone also loads the default curlrc.
        ["--disable", "--config", curlrc]
      elsif curlrc
        # This matches legacy behaviour: `HOMEBREW_CURLRC` was a bool,
        # omitting `--disable` when present.
        []
      else
        ["--disable"]
      end
    end
    private_class_method :curl_config_args

    sig { params(user_agent: T.nilable(T.any(String, Symbol))).returns(String) }
    module_function def curl_user_agent(user_agent)
      case user_agent
      when :browser, :fake
        HOMEBREW_USER_AGENT_FAKE_SAFARI
      when :default, nil
        HOMEBREW_USER_AGENT_CURL
      when String
        user_agent
      else
        raise TypeError, ":user_agent must be :browser/:fake, :default, :curl, or a String"
      end
    end
    private_class_method :curl_user_agent

    sig { params(url: String, resolved_url: String).returns(T::Boolean) }
    module_function def insecure_redirect?(url:, resolved_url:)
      Homebrew::EnvConfig.no_insecure_redirect? &&
        url.start_with?("https://") && !resolved_url.start_with?("https://")
    end

    sig { returns(T::Array[String]) }
    module_function def https_redirect_curl_args
      HTTPS_REDIRECT_CURL_ARGS
    end

    # Keep redirect policy in sync with setup_curl_args in utils/curl.sh.
    sig { params(args: T::Array[String]).returns(T::Array[String]) }
    module_function def no_insecure_redirect_curl_args(args)
      return args unless Homebrew::EnvConfig.no_insecure_redirect?

      # `--proto-redir =https` tells `curl --location` to reject any redirect
      # target that is not HTTPS. Drop caller-provided values first so they
      # cannot relax the HTTPS-only redirect policy.
      args = args.each_with_index.filter_map do |arg, i|
        next if arg == "--proto-redir"
        next if i.positive? && args.fetch(i - 1) == "--proto-redir"
        next if arg.start_with?("--proto-redir=")

        arg
      end
      return args unless args.include?("--location")

      # This blocks an HTTPS request from following a redirect to HTTP at the
      # curl layer, including cases where a preflight request saw a different
      # redirect chain than the real download.
      [*https_redirect_curl_args, *args]
    end
  end
end
