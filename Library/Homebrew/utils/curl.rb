# typed: strict
# frozen_string_literal: true

require "utils/output"

require "open3"
require "timeout"

require "utils/timer"
require "utils/curl/responses"
require "system_command"
require "utils/curl/args"
require "utils/curl/checksum"
require "utils/curl/content"
require "utils/curl/download"
require "utils/curl/headers"

module Utils
  # Helper function for interacting with `curl`.
  module Curl
    include SystemCommand::Mixin
    extend SystemCommand::Mixin
    include Utils::Output::Mixin
    extend Utils::Output::Mixin
    extend T::Helpers

    requires_ancestor { Kernel }

    # Error returned when the server sent data curl could not parse.
    CURL_WEIRD_SERVER_REPLY_EXIT_CODE = 8

    # Error returned when `--fail` is used and the HTTP server returns an error
    # code that is >= 400.
    CURL_HTTP_RETURNED_ERROR_EXIT_CODE = 22

    # Error returned when an operation took longer than the given timeout.
    CURL_OPERATION_TIMEOUT_EXIT_CODE = 28

    # Error returned when the server closed the connection without replying.
    CURL_GOT_NOTHING_EXIT_CODE = 52

    # Error returned when curl gets an error from the lowest networking layers
    # that the receiving of data failed.
    CURL_RECV_ERROR_EXIT_CODE = 56

    CURL_RETRYABLE_EXIT_CODES = T.let([
      CURL_GOT_NOTHING_EXIT_CODE,
      CURL_RECV_ERROR_EXIT_CODE,
    ].freeze, T::Array[Integer])

    # Failures that can occur after the request has been sent.
    CURL_REQUEST_SENT_EXIT_CODES = T.let([
      CURL_OPERATION_TIMEOUT_EXIT_CODE,
      *CURL_RETRYABLE_EXIT_CODES,
    ].freeze, T::Array[Integer])

    # This regex is used to extract the part of an ETag within quotation marks,
    # ignoring any leading weak validator indicator (`W/`). This simplifies
    # ETag comparison in `#curl_check_http_content`.
    ETAG_VALUE_REGEX = %r{^(?:[wW]/)?"((?:[^"]|\\")*)"}

    # HTTP responses and body content are typically separated by a double
    # `CRLF` (whereas HTTP header lines are separated by a single `CRLF`).
    # In rare cases, this can also be a double newline (`\n\n`).
    HTTP_RESPONSE_BODY_SEPARATOR = "\r\n\r\n"

    # This regex is used to isolate the parts of an HTTP status line, namely
    # the status code and any following descriptive text (e.g. `Not Found`).
    HTTP_STATUS_LINE_REGEX = %r{^HTTP/.* (?<code>\d+)(?: (?<text>[^\r\n]+))?}

    HTTPS_REDIRECT_CURL_ARGS = ["--proto-redir", "=https"].freeze

    # A `--progress-bar` percentage (e.g. "50.0%"); may belong to an earlier,
    # unrelated request, so it's stripped rather than kept.
    PROGRESS_BAR_REGEX = /\A#*\s*\d{1,3}\.\d%\s*/

    private_constant :CURL_WEIRD_SERVER_REPLY_EXIT_CODE,
                     :CURL_HTTP_RETURNED_ERROR_EXIT_CODE,
                     :CURL_RECV_ERROR_EXIT_CODE,
                     :CURL_OPERATION_TIMEOUT_EXIT_CODE,
                     :CURL_GOT_NOTHING_EXIT_CODE,
                     :CURL_RETRYABLE_EXIT_CODES, :CURL_REQUEST_SENT_EXIT_CODES,
                     :ETAG_VALUE_REGEX, :HTTP_RESPONSE_BODY_SEPARATOR,
                     :HTTP_STATUS_LINE_REGEX,
                     :HTTPS_REDIRECT_CURL_ARGS, :PROGRESS_BAR_REGEX

    include Responses
    extend Responses

    private :http_status_ok?, :parse_curl_output, :curl_response_last_location,
            :curl_response_follow_redirections, :parse_curl_response,
            :url_protected_by_cloudflare?, :url_protected_by_incapsula?

    module_function

    sig { params(use_homebrew_curl: T::Boolean).returns(T.any(Pathname, String)) }
    def curl_executable(use_homebrew_curl: false)
      return HOMEBREW_BREWED_CURL_PATH if use_homebrew_curl

      @curl_executable ||= T.let(HOMEBREW_SHIMS_PATH/"shared/curl", T.nilable(T.any(Pathname, String)))
    end

    sig { returns(String) }
    def curl_path
      @curl_path ||= Utils.popen_read(curl_executable, "--homebrew=print-path").chomp
      odie("Failed to get curl path") if @curl_path.blank?
      @curl_path
    end

    sig { void }
    def clear_path_cache
      ENV.delete("HOMEBREW_CURL_VERSION")
      ENV.delete("HOMEBREW_CURL_VERSION_PATH")
      @curl_path = T.let(nil, T.nilable(String))
      @curl_version = nil
      @curl_supports_fail_with_body = T.let(nil, T.nilable(T::Hash[T.any(Pathname, String), T::Boolean]))
      @curl_supports_tls13 = T.let(nil, T.nilable(T::Hash[T.any(Pathname, String), T::Boolean]))
    end

    sig { params(use_homebrew_curl: T::Boolean).returns(Version) }
    def curl_version(use_homebrew_curl: false)
      if use_homebrew_curl
        require "keg"

        return Keg.for(HOMEBREW_BREWED_CURL_PATH).version.version
      end

      # setup_curl in utils/curl.sh passes the version for its selected executable.
      if (version = ENV.fetch("HOMEBREW_CURL_VERSION", nil))&.match?(/\A\d+\.\d+(?:\.\d+)?\z/) &&
         curl_path == ENV["HOMEBREW_CURL_VERSION_PATH"] && curl_path == ENV["HOMEBREW_CURL"]
        return Version.new(version)
      end

      @curl_version ||= T.let({}, T.nilable(T::Hash[String, Version]))
      @curl_version[curl_path] ||= begin
        # Version probes must not include a download strategy's headers or `--retry`,
        # which `curl_args` would check this version for.
        result = curl_with_workarounds("-V", print_stderr: false, show_output: true, retries: nil)
        version = result.stdout[/curl (\d+(?:\.\d+)+)/, 1]
        if !result.success? || version.nil?
          require "utils/tool"
          Utils::Tool.invalidate_cache(:curl)
          result.assert_success!
          odie("Failed to parse curl version from #{result.stdout}")
        end
        Version.new(version)
      end
    end

    sig { returns(T::Boolean) }
    def curl_supports_fail_with_body?
      @curl_supports_fail_with_body ||= Hash.new { |h, key| h[key] = curl_version >= Version.new("7.76.0") }
      @curl_supports_fail_with_body[curl_path]
    end

    # Arguments that return an error when the HTTP response code is 400 or greater and, when the curl in use
    # supports `--fail-with-body`, continue to return body content.
    sig { params(use_homebrew_curl: T::Boolean).returns(T::Array[String]) }
    def curl_fail_with_body_args(use_homebrew_curl: false)
      # `--fail-with-body` needs curl 7.76.0, so older curls drop the body instead.
      return ["--fail"] if !use_homebrew_curl && !curl_supports_fail_with_body?

      # A curlrc can enable `--fail`, which curl before 8.17.0 rejects alongside `--fail-with-body`.
      ["--no-fail", "--fail-with-body"]
    end

    # Arguments that write the HTTP response code between `prefix` and `suffix` after the response.
    sig { params(prefix: String, suffix: String).returns(T::Array[String]) }
    def curl_http_code_write_out_args(prefix: "", suffix: "")
      # This is a Curl format token, not a Ruby one.
      # rubocop:disable Style/FormatStringToken
      ["--write-out", "#{prefix}%{http_code}#{suffix}"]
      # rubocop:enable Style/FormatStringToken
    end

    sig { returns(T::Boolean) }
    def curl_supports_tls13?
      @curl_supports_tls13 ||= Hash.new do |h, key|
        h[key] = SystemCommand.quiet_system(curl_executable, args: curl_args("--tlsv1.3", "--head", "https://brew.sh/"))
      end
      @curl_supports_tls13[curl_path]
    end
  end
end
