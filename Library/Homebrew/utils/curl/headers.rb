# typed: strict
# frozen_string_literal: true

module Utils
  module Curl
    sig {
      overridable.params(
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
    module_function def curl(
      *args, secrets: [], print_stdout: true, print_stderr: false, debug: nil, verbose: nil, timeout: nil,
      use_homebrew_curl: false, connect_timeout: nil, max_time: nil, retries: Homebrew::EnvConfig.curl_retries.to_i,
      retry_max_time: nil, show_error: true, cookies: nil, header: nil, referer: nil, user_agent: nil
    )
      result = curl_with_workarounds(
        *args, secrets:, print_stdout:, print_stderr:, debug:, verbose:, timeout:, use_homebrew_curl:,
        connect_timeout:, max_time:, retries:, retry_max_time:, show_error:, cookies:, header:, referer:, user_agent:
      )
      result.assert_success!
      result
    end

    # Run after `Tty.collapse_carriage_returns`; a bar-only line becomes empty.
    sig { params(string: String).returns(String) }
    module_function def strip_progress_bar(string)
      string.split("\n", -1).map { |line| line.sub(PROGRESS_BAR_REGEX, "") }.join("\n")
    end

    sig {
      overridable.params(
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
    module_function def curl_output(
      *args,
      secrets: [], print_stdout: false, print_stderr: false, debug: nil, verbose: nil, timeout: nil,
      use_homebrew_curl: false, connect_timeout: nil, max_time: nil, retries: Homebrew::EnvConfig.curl_retries.to_i,
      retry_max_time: nil, show_error: true, cookies: nil, header: nil, referer: nil, user_agent: nil
    )
      curl_with_workarounds(
        *args,
        secrets:, print_stdout:, print_stderr:, debug:, verbose:, timeout:, use_homebrew_curl:, connect_timeout:,
        max_time:, retries:, retry_max_time:, show_output: true, show_error:, cookies:, header:, referer:,
        user_agent:
      )
    end

    # `timeout` applies to each curl process; `deadline` bounds all requests.
    sig {
      params(
        args:              String,
        wanted_headers:    T::Array[String],
        timeout:           T.nilable(T.any(Integer, Float)),
        deadline:          T.nilable(Time),
        secrets:           T.any(String, T::Array[String]),
        print_stdout:      T.any(T::Boolean, Symbol),
        print_stderr:      T.any(T::Boolean, Symbol),
        debug:             T.nilable(T::Boolean),
        verbose:           T.nilable(T::Boolean),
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
      ).returns(T::Hash[Symbol, T.untyped])
    }
    module_function def curl_headers(
      *args, wanted_headers: [], timeout: nil, deadline: nil, secrets: [], print_stdout: false, print_stderr: false,
      debug: nil, verbose: nil, use_homebrew_curl: false, connect_timeout: nil, max_time: nil,
      retries: Homebrew::EnvConfig.curl_retries.to_i, retry_max_time: nil, show_error: true, cookies: nil,
      header: nil, referer: nil, user_agent: nil
    )
      base_args = ["--fail", "--location", "--silent"]
      get_retry_args = []
      is_post_request = configure_header_request(args, base_args, get_retry_args)

      # This is a workaround for https://github.com/Homebrew/brew/issues/18213
      get_retry_args << "--http1.1" if curl_version >= Version.new("8.7") && curl_version < Version.new("8.10")

      [[], get_retry_args].each do |request_args|
        result = curl_output(
          *base_args, *request_args, *args, secrets:, print_stdout:, print_stderr:, debug:, verbose:,
          timeout: [timeout, Utils::Timer.remaining!(deadline)].compact.min, use_homebrew_curl:, connect_timeout:,
          max_time:, retries:, retry_max_time:, show_error:, cookies:, header:, referer:, user_agent:
        )

        # We still receive usable headers with certain non-successful exit
        # statuses, so we special case them below.
        if result.success? || [
          CURL_WEIRD_SERVER_REPLY_EXIT_CODE,
          CURL_HTTP_RETURNED_ERROR_EXIT_CODE,
          CURL_RECV_ERROR_EXIT_CODE,
        ].include?(result.exit_status)
          parsed_output = parse_curl_output(result.stdout)
          return parsed_output if is_post_request

          if request_args.empty?
            # If we didn't get any wanted header yet, retry using `GET`.
            next if wanted_headers.any? &&
                    parsed_output.fetch(:responses).none? { |r| r.fetch(:headers).keys.intersect?(wanted_headers) }

            # Some CDNs respond with 400 codes for `HEAD` but resolve with `GET`.
            next if (400..499).cover?(parsed_output.fetch(:responses).last&.fetch(:status_code).to_i)
          end

          return parsed_output if result.success? ||
                                  result.exit_status == CURL_WEIRD_SERVER_REPLY_EXIT_CODE
        end

        result.assert_success!
      end

      # Unreachable: the last request above always returns or raises.
      # simplecov:disable
      {}
      # simplecov:enable
    end

    sig {
      params(args: T::Array[String], base_args: T::Array[String], get_retry_args: T::Array[String])
        .returns(T::Boolean)
    }
    module_function def configure_header_request(args, base_args, get_retry_args)
      if (is_post_request = args.include?("POST"))
        base_args << "--dump-header" << "-"
      else
        base_args << "--head"
        get_retry_args << "--request" << "GET"
      end

      is_post_request
    end
    private_class_method :configure_header_request
  end
end
