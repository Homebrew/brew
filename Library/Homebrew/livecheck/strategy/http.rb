# typed: strict
# frozen_string_literal: true

module Homebrew
  module Livecheck
    module Strategy
      # Creates `curl` `--data` or `--json` arguments (for `POST` requests`)
      # from related `livecheck` block `url` options.
      #
      # @param post_form [Hash, nil] data to encode using `URI::encode_www_form`
      # @param post_json [Hash, nil] data to encode using `JSON::generate`
      # @return [Array]
      sig {
        params(
          post_form: T.nilable(T::Hash[Symbol, String]),
          post_json: T.nilable(T::Hash[Symbol, T.anything]),
        ).returns(T::Array[String])
      }
      def self.post_args(post_form: nil, post_json: nil)
        args = if post_form.present?
          require "uri"
          ["--data", URI.encode_www_form(post_form)]
        elsif post_json.present?
          require "json"
          ["--json", JSON.generate(post_json)]
        else
          []
        end

        if (content_length = args[1]&.length)
          args << "--header" << "Content-Length: #{content_length}"
        end

        args
      end

      # Collects HTTP response headers, starting with the provided URL.
      # Redirections will be followed and all the response headers are
      # collected into an array of hashes.
      #
      # @param url [String] the URL to fetch
      # @param options [Options] options to modify behavior
      # @return [Array]
      sig {
        params(
          url:     String,
          options: Options,
        ).returns(T::Array[T::Hash[String, T.any(String, T::Array[String])]])
      }
      def self.page_headers(url, options: Options.new)
        headers = []

        if options.post_form || options.post_json
          curl_post_args = ["--request", "POST", *post_args(
            post_form: options.post_form,
            post_json: options.post_json,
          )]
        end

        user_agents = if options.user_agent
          [options.user_agent]
        else
          [:default, :browser]
        end

        user_agents.each_with_index do |user_agent, i|
          begin
            parsed_output = curl_headers(
              *curl_post_args,
              *REDIRECTION_CURL_ARGS,
              url,
              wanted_headers:    ["location", "content-disposition"],
              use_homebrew_curl: options.homebrew_curl || false,
              cookies:           options.cookies,
              header:            options.header,
              referer:           options.referer,
              user_agent:,
              **DEFAULT_CURL_OPTIONS,
            )
          rescue ErrorDuringExecution
            next
          end

          parsed_output[:responses]&.each { |response| headers << response[:headers] }
          next unless headers.present?

          if i.positive?
            Utils::Output.odeprecated(
              "the user agent fallback in `page_headers`",
              "the `user_agent:` option in a `livecheck` block",
            )
          end

          break
        end

        headers
      end

      # Fetches the content at the URL and returns a hash containing the
      # content and, if there are any redirections, the final URL.
      # If `curl` encounters an error, the hash will contain a `:messages`
      # array with the error message instead.
      #
      # @param url [String] the URL of the content to check
      # @param options [Options] options to modify behavior
      # @return [Hash]
      sig { params(url: String, options: Options).returns(T::Hash[Symbol, T.untyped]) }
      def self.page_content(url, options: Options.new)
        if options.post_form || options.post_json
          curl_post_args = ["--request", "POST", *post_args(
            post_form: options.post_form,
            post_json: options.post_json,
          )]
        end

        args = if options.compressed == false
          PAGE_CONTENT_CURL_ARGS
        else
          PAGE_CONTENT_CURL_ARGS + ["--compressed"]
        end

        user_agents = if options.user_agent
          [options.user_agent]
        else
          [:default, :browser]
        end

        use_homebrew_curl = options.homebrew_curl || !curl_supports_fail_with_body? || false
        stderr = T.let(nil, T.nilable(String))
        user_agents.each_with_index do |user_agent, i|
          stdout, stderr, status = curl_output(
            *curl_post_args,
            # Return an error when the HTTP response code is 400 or greater but
            # continue to return body content
            *curl_fail_with_body_args(use_homebrew_curl:),
            *args,
            url,
            **DEFAULT_CURL_OPTIONS,
            use_homebrew_curl:,
            cookies:           options.cookies,
            header:            options.header,
            referer:           options.referer,
            user_agent:,
          )
          next unless status.success?

          if i.positive?
            Utils::Output.odeprecated(
              "the user agent fallback in `page_content`",
              "the `user_agent:` option in a `livecheck` block",
            )
          end

          # stdout contains the header information followed by the page content.
          # We use #scrub here to avoid "invalid byte sequence in UTF-8" errors.
          output = stdout.scrub

          # Separate the head(s)/body and identify the final URL (after any
          # redirections)
          parsed_output = parse_curl_output(output, max_iterations: MAX_PARSE_ITERATIONS)
          final_url = curl_response_last_location(parsed_output[:responses], absolutize: true, base_url: url)

          data = { content: parsed_output[:body] }
          data[:final_url] = final_url if final_url.present? && final_url != url
          return data
        end

        error_msgs = stderr&.scan(/^curl:.+$/)
        { messages: error_msgs.presence || ["cURL failed without a detectable error"] }
      end
    end
  end
end
