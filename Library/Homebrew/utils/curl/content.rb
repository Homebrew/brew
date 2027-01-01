# typed: strict
# frozen_string_literal: true

module Utils
  module Curl
    sig {
      params(url: String, url_type: String, specs: T::Hash[Symbol, String],
             user_agents: T::Array[T.any(String, Symbol)], referer: T.nilable(String),
             check_content: T::Boolean, strict: T::Boolean, use_homebrew_curl: T::Boolean).returns(T.nilable(String))
    }
    module_function def curl_check_http_content(url, url_type, specs: {}, user_agents: [:default], referer: nil,
                                                check_content: false, strict: false, use_homebrew_curl: false)
      return unless url.start_with? "http"

      secure_url = url.sub(/\Ahttp:/, "https:")
      secure_details = T.let(nil, T.nilable(T::Hash[Symbol, T.untyped]))
      secure = url == secure_url
      unless secure
        user_agents.each do |user_agent|
          candidate = curl_http_content_headers_and_checksum(secure_url, specs:, hash_needed: true,
                                                            use_homebrew_curl:, user_agent:, referer:)
          next unless http_status_ok?(candidate[:status_code])

          secure_details = candidate
          user_agents = [user_agent]
          break
        rescue Timeout::Error
          next
        end
      end

      details = T.let({}, T::Hash[Symbol, T.untyped])
      attempts = 0
      # The body is only read to compare an HTTP URL with its HTTPS counterpart.
      head_only = T.let(secure, T::Boolean)
      user_agents.each do |user_agent|
        loop do
          details = curl_http_content_headers_and_checksum(
            url,
            specs:,
            hash_needed: !secure_details.nil?,
            head_only:,
            use_homebrew_curl:,
            user_agent:,
            referer:,
          )

          if head_only && head_rejected?(details[:status_code], details[:exit_status])
            head_only = false
            next
          end

          break unless CURL_RETRYABLE_EXIT_CODES.include?(details[:exit_status])

          attempts += 1
          break if attempts >= Homebrew::EnvConfig.curl_retries.to_i
        end

        break if http_status_ok?(details[:status_code])
      end

      check_http_response(url, url_type, details, secure_details, strict:, check_content:)
    end

    sig {
      params(url: String, url_type: String, details: T::Hash[Symbol, T.untyped],
             secure_details: T.nilable(T::Hash[Symbol, T.untyped]), strict: T::Boolean, check_content: T::Boolean)
        .returns(T.nilable(String))
    }
    module_function def check_http_response(url, url_type, details, secure_details, strict:, check_content:)
      return "The #{url_type} #{url} is not reachable" unless details[:status_code]

      unless http_status_ok?(details[:status_code])
        return if protected_response?(details[:responses])

        error = http_status_error(url, url_type, details[:status_code])
        return error if error
      end

      if details[:final_url].present? && insecure_redirect?(url:, resolved_url: details[:final_url])
        return "The #{url_type} #{url} redirects back to HTTP"
      end

      return unless secure_details

      check_https_alternative(url, url_type, details, secure_details, strict:, check_content:)
    end
    private_class_method :check_http_response

    sig { params(responses: T::Array[T::Hash[Symbol, Object]]).returns(T::Boolean) }
    module_function def protected_response?(responses)
      responses.any? do |response|
        url_protected_by_cloudflare?(response) || url_protected_by_incapsula?(response)
      end
    end
    private_class_method :protected_response?

    sig {
      params(url: String, url_type: String, details: T::Hash[Symbol, Object], secure_details: T::Hash[Symbol, Object],
             strict: T::Boolean, check_content: T::Boolean).returns(T.nilable(String))
    }
    module_function def check_https_alternative(url, url_type, details, secure_details, strict:, check_content:)
      return unless http_status_ok?(details[:status_code].to_s)

      metadata_match = [:etag, :content_length].any? do |key|
        details[key] && details[key] == secure_details[key]
      end
      file_match = details[:file_hash] == secure_details[:file_hash]

      http_with_https_available =
        url.start_with?("http://") && secure_details[:final_url].to_s.start_with?("https://")

      use_https = "The #{url_type} #{url} should use HTTPS rather than HTTP"
      return use_https if (metadata_match || file_match) && http_with_https_available

      return unless check_content

      http_file = details[:file]
      https_file = secure_details[:file]
      return if !http_file.is_a?(String) || !https_file.is_a?(String)

      compare_http_content(http_file, https_file, url, url_type, http_with_https_available:, strict:)
    end
    private_class_method :check_https_alternative

    sig { params(url: String, url_type: String, status_code: String).returns(T.nilable(String)) }
    module_function def http_status_error(url, url_type, status_code)
      # TODO: `utils/shared_audits` requires this file in turn.
      require "utils/shared_audits"

      # https://github.com/Homebrew/brew/issues/13789
      # If the `:homepage` of a formula is private, it will fail an `audit`
      # since there's no way to specify a `strategy` with `using:` and
      # GitHub does not authorize access to the web UI using token
      #
      # Strategy:
      # If the `:homepage` 404s, it's a GitHub link and we have a token then
      # check the API (which does use tokens) for the repository
      github_repo_regex = %r{https?://github\.com/(?<user>[^/]+)/(?<repo>[^/]+)/?.*}
      user = url[github_repo_regex, :user]
      repo = url[github_repo_regex, :repo]
      if url_type != SharedAudits::URL_TYPE_HOMEPAGE || status_code != "404" ||
         user.nil? || repo.nil? || Homebrew::EnvConfig.github_api_token.blank?
        return "The #{url_type} #{url} is not reachable (HTTP status code #{status_code})"
      end

      "Unable to find homepage" if SharedAudits.github_repo_data(user, repo).nil?
    end
    private_class_method :http_status_error

    sig {
      params(http_file: T.nilable(String), https_file: T.nilable(String), url: String, url_type: String,
             http_with_https_available: T::Boolean, strict: T::Boolean)
        .returns(T.nilable(String))
    }
    module_function def compare_http_content(http_file, https_file, url, url_type, http_with_https_available:,
                                             strict:)
      http_content = normalized_http_content(http_file)
      https_content = normalized_http_content(https_file)
      return if !http_content || !https_content
      if http_with_https_available && http_content == https_content
        return "The #{url_type} #{url} should use HTTPS rather than HTTP"
      end
      return unless strict
      return unless similar_content_length?(http_content, https_content)

      "The #{url_type} #{url} may be able to use HTTPS rather than HTTP. Please verify it in a browser."
    end
    private_class_method :compare_http_content

    # Generated IDs and timestamps can change the content without changing its size.
    sig { params(http: String, https: String).returns(T::Boolean) }
    module_function def similar_content_length?(http, https)
      return true if http.length == https.length
      return false if http.empty?

      (90..110).cover?(https.length * 100 / http.length)
    end
    private_class_method :similar_content_length?

    # Some servers reject HEAD but serve GET. DNS and connection failures
    # happen before the request is sent.
    sig { params(status_code: T.nilable(String), exit_status: T.nilable(Integer)).returns(T::Boolean) }
    module_function def head_rejected?(status_code, exit_status)
      return !http_status_ok?(status_code) if status_code

      CURL_REQUEST_SENT_EXIT_CODES.include?(exit_status)
    end
    private_class_method :head_rejected?

    sig { params(file: T.nilable(String)).returns(T.nilable(String)) }
    module_function def normalized_http_content(file)
      return unless file

      no_protocol_file_contents = %r{https?:\\?/\\?/}
      content = file.scrub.gsub(no_protocol_file_contents, "/")
      # Each side may declare a different charset, so compare both as UTF-8.
      content.encode("UTF-8", invalid: :replace, undef: :replace)
    rescue Encoding::ConverterNotFoundError
      # e.g. Windows-1258 has no converter, so compare it as it is.
      content
    end
    private_class_method :normalized_http_content
  end
end
