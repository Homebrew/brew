# typed: strict
# frozen_string_literal: true

module Utils
  module Curl
    sig {
      params(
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
        show_output:       T.nilable(T::Boolean),
        show_error:        T.nilable(T::Boolean),
        cookies:           T.nilable(T::Hash[String, String]),
        header:            T.nilable(T.any(String, T::Array[String])),
        referer:           T.nilable(String),
        user_agent:        T.nilable(T.any(String, Symbol)),
      ).returns(SystemCommand::Result)
    }
    module_function def curl_with_workarounds(
      *args,
      secrets: [], print_stdout: false, print_stderr: false, debug: nil, verbose: nil, timeout: nil,
      use_homebrew_curl: false, connect_timeout: nil, max_time: nil, retries: Homebrew::EnvConfig.curl_retries.to_i,
      retry_max_time: nil, show_output: false, show_error: true, cookies: nil, header: nil, referer: nil,
      user_agent: nil
    )
      args = no_insecure_redirect_curl_args(args)
      end_time = Time.now + timeout if timeout

      input = +""
      # Keep header input in sync with setup_curl_header in utils/curl.sh.
      command_args = curl_args(
        *args,
        connect_timeout:, max_time:, retries:, retry_max_time:, show_output:, show_error:, cookies:, header:,
        referer:, user_agent:, use_homebrew_curl:
      ).each_with_object([]) do |arg, filtered_args|
        if filtered_args.last == "--header" && arg.match?(/\AAuthorization:/i)
          # odeprecated "Remove this version check and the older-curl branches when the minimum curl is 7.55."
          header_input_supported =
            curl_version(use_homebrew_curl:) >= Version.new(HOMEBREW_CURL_HEADER_FILE_MIN_VERSION)
          if header_input_supported || arg != "Authorization: #{HOMEBREW_GITHUB_PACKAGES_ANONYMOUS_AUTH}"
            filtered_args.pop
            input << "#{arg}\n" if header_input_supported
            next
          end
        end
        filtered_args << arg
      end
      command_args += ["--header", "@-"] unless input.empty?

      result = system_command curl_executable(use_homebrew_curl:),
                              args:         command_args,
                              input:,
                              print_stdout:,
                              print_stderr:,
                              debug:,
                              verbose:,
                              secrets:,
                              timeout:      Utils::Timer.remaining(end_time)

      return result if result.success? || args.include?("--http1.1")

      check_curl_timeout(timeout, result)

      # Error in the HTTP2 framing layer
      if result.exit_status == 16
        return curl_with_workarounds(
          *args, "--http1.1",
          secrets:, print_stdout:, print_stderr:, debug:, verbose:, timeout: Utils::Timer.remaining(end_time),
          use_homebrew_curl:, connect_timeout:, max_time:, retries:, retry_max_time:, show_output:, show_error:,
          cookies:, header:, referer:, user_agent:
        )
      end

      # This is a workaround for https://github.com/curl/curl/issues/1618.
      if result.exit_status == 56 # Unexpected EOF
        out = curl_output("-V", use_homebrew_curl:).stdout

        # If `curl` doesn't support HTTP2, the exception is unrelated to this bug.
        return result unless out.include?("HTTP2")

        # The bug is fixed in `curl` >= 7.60.0.
        curl_version = out[/curl (\d+(?:\.\d+)+)/, 1]
        return result if Gem::Version.new(curl_version) >= Gem::Version.new("7.60.0")

        return curl_with_workarounds(
          *args, "--http1.1",
          secrets:, print_stdout:, print_stderr:, debug:, verbose:, timeout: Utils::Timer.remaining!(end_time),
          use_homebrew_curl:, connect_timeout:, max_time:, retries:, retry_max_time:, show_output:, show_error:,
          cookies:, header:, referer:, user_agent:
        )
      end

      result
    end

    sig { params(timeout: T.nilable(T.any(Integer, Float)), result: SystemCommand::Result).void }
    module_function def check_curl_timeout(timeout, result)
      raise Timeout::Error, result.stderr.lines.fetch(-1).chomp if timeout && result.status.exitstatus == 28
    end
    private_class_method :check_curl_timeout

    # `timeout` covers the resume probe and the download together.
    sig {
      params(
        args:              String,
        to:                T.any(Pathname, String),
        try_partial:       T::Boolean,
        timeout:           T.nilable(T.any(Integer, Float)),
        secrets:           T.any(String, T::Array[String]),
        print_stdout:      T.any(T::Boolean, Symbol),
        use_homebrew_curl: T::Boolean,
        retries:           T.nilable(Integer),
        show_error:        T.nilable(T::Boolean),
        header:            T.nilable(T.any(String, T::Array[String])),
      ).returns(T.nilable(SystemCommand::Result))
    }
    module_function def curl_download(
      *args, to:, try_partial: false, timeout: nil, secrets: [], print_stdout: true, use_homebrew_curl: false,
      retries: Homebrew::EnvConfig.curl_retries.to_i, show_error: true, header: nil
    )
      end_time = Time.now + timeout if timeout
      destination = Pathname(to)
      destination.dirname.mkpath

      args = ["--location", *args]

      if try_partial && destination.exist?
        headers = begin
          parsed_output = curl_headers(
            *args, secrets:, use_homebrew_curl:, retries:, show_error:, header:,
            wanted_headers: ["accept-ranges"], deadline: end_time
          )
          parsed_output.fetch(:responses).last&.fetch(:headers) || {}
        rescue ErrorDuringExecution
          # Ignore errors here and let actual download fail instead.
          {}
        end

        # Any value for `Accept-Ranges` other than `none` indicates that the server
        # supports partial requests. Its absence indicates no support.
        supports_partial = headers.fetch("accept-ranges", "none") != "none"
        content_length = headers["content-length"]&.to_i

        if supports_partial
          # We've already downloaded all bytes.
          return if destination.size == content_length

          args = ["--continue-at", "-", *args]
        end
      end

      args = ["--remote-time", "--output", destination.to_s, *args]

      curl(
        *args, secrets:, print_stdout:, timeout: Utils::Timer.remaining!(end_time), use_homebrew_curl:,
        retries:, show_error:, header:
      )
    rescue ErrorDuringExecution => e
      raise if e.exitstatus != 23 # CURLE_WRITE_ERROR

      error_message = strip_progress_bar(Tty.collapse_carriage_returns(e.stderr)).strip
      raise DownloadWriteError, <<~EOS
        Could not write download to #{destination}
        Check that the destination has enough free disk space and is writable.
        #{error_message}
      EOS
    end
  end
end
