# typed: strict
# frozen_string_literal: true

module Utils
  module Curl
    module_function

    sig {
      params(url: String, url_type: String, specs: T::Hash[Symbol, String],
             user_agents: T::Array[T.any(String, Symbol)], referer: T.nilable(String),
             check_content: T::Boolean, strict: T::Boolean, use_homebrew_curl: T::Boolean).returns(T.nilable(String))
    }
    def curl_check_http_content(url, url_type, specs: {}, user_agents: [:default], referer: nil,
                                check_content: false, strict: false, use_homebrew_curl: false)
      return unless url.start_with? "http"

      secure_url = url.sub(/\Ahttp:/, "https:")
      secure_details = T.let(nil, T.nilable(T::Hash[Symbol, T.untyped]))
      hash_needed = T.let(false, T::Boolean)
      if url != secure_url
        user_agents.each do |user_agent|
          secure_details = begin
            curl_http_content_headers_and_checksum(secure_url, specs:, hash_needed: true, use_homebrew_curl:,
                                                   user_agent:, referer:)
          rescue Timeout::Error
            next
          end

          next unless http_status_ok?(secure_details[:status_code])

          hash_needed = true
          user_agents = [user_agent]
          break
        end
      end

      details = T.let({}, T::Hash[Symbol, T.untyped])
      attempts = 0
      # The body is only read to compare an HTTP URL with its HTTPS counterpart.
      head_only = T.let(false, T::Boolean)
      head_only = true if url == secure_url
      user_agents.each do |user_agent|
        loop do
          details = curl_http_content_headers_and_checksum(
            url,
            specs:,
            hash_needed:,
            head_only:,
            use_homebrew_curl:,
            user_agent:,
            referer:,
          )

          # Some servers reject `HEAD` but serve `GET`.
          # DNS and connection failures happen before the request is sent.
          head_rejected = if (status_code = details[:status_code])
            !http_status_ok?(status_code)
          else
            CURL_REQUEST_SENT_EXIT_CODES.include?(details[:exit_status])
          end

          if head_only && head_rejected
            head_only = false
            next
          end

          # Retry on network issues
          break if details[:exit_status] != 52 && details[:exit_status] != 56

          attempts += 1
          break if attempts >= Homebrew::EnvConfig.curl_retries.to_i
        end

        break if http_status_ok?(details[:status_code])
      end

      return "The #{url_type} #{url} is not reachable" unless details[:status_code]

      unless http_status_ok?(details[:status_code])
        return if details[:responses].any? do |response|
          url_protected_by_cloudflare?(response) || url_protected_by_incapsula?(response)
        end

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
        if url_type != SharedAudits::URL_TYPE_HOMEPAGE || details[:status_code] != "404" ||
           user.nil? || repo.nil? || Homebrew::EnvConfig.github_api_token.blank?
          return "The #{url_type} #{url} is not reachable (HTTP status code #{details[:status_code]})"
        end

        if SharedAudits.github_repo_data(user, repo).nil?
          "Unable to find homepage"
        end
      end

      if details[:final_url].present? && insecure_redirect?(url:, resolved_url: details[:final_url])
        return "The #{url_type} #{url} redirects back to HTTP"
      end

      return unless secure_details
      return if !http_status_ok?(details[:status_code]) || !http_status_ok?(secure_details[:status_code])

      metadata_match = [:etag, :content_length].any? do |key|
        details[key] && details[key] == secure_details[key]
      end
      file_match = details[:file_hash] == secure_details[:file_hash]

      http_with_https_available =
        url.start_with?("http://") &&
        secure_details[:final_url].present? && secure_details[:final_url].start_with?("https://")

      if (metadata_match || file_match) && http_with_https_available
        return "The #{url_type} #{url} should use HTTPS rather than HTTP"
      end

      return unless check_content

      no_protocol_file_contents = %r{https?:\\?/\\?/}
      http_content, https_content = [details, secure_details].map do |response|
        content = response[:file]&.scrub&.gsub(no_protocol_file_contents, "/")
        # Each side may declare a different charset, so compare both as UTF-8.
        content&.encode("UTF-8", invalid: :replace, undef: :replace)
      rescue Encoding::ConverterNotFoundError
        # e.g. Windows-1258 has no converter, so compare it as it is.
        content
      end

      # Check for the same content after removing all protocols
      if http_content && https_content && (http_content == https_content) && http_with_https_available
        return "The #{url_type} #{url} should use HTTPS rather than HTTP"
      end

      return unless strict

      # Same size, different content after normalization
      # (typical causes: Generated ID, Timestamp, Unix time)
      if http_content.length == https_content.length
        return "The #{url_type} #{url} may be able to use HTTPS rather than HTTP. Please verify it in a browser."
      end

      lenratio = (https_content.length * 100 / http_content.length).to_i
      return unless (90..110).cover?(lenratio)

      "The #{url_type} #{url} may be able to use HTTPS rather than HTTP. Please verify it in a browser."
    end
  end
end
