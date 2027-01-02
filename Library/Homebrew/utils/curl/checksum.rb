# typed: strict
# frozen_string_literal: true

module Utils
  module Curl
    sig {
      params(
        url:               String,
        specs:             T::Hash[Symbol, String],
        hash_needed:       T::Boolean,
        head_only:         T::Boolean,
        use_homebrew_curl: T::Boolean,
        user_agent:        T.any(String, Symbol),
        referer:           T.nilable(String),
      ).returns(T::Hash[Symbol, T.untyped])
    }
    module_function def curl_http_content_headers_and_checksum(
      url, specs: {}, hash_needed: false, head_only: false,
      use_homebrew_curl: false, user_agent: :default, referer: nil
    )
      file = Tempfile.new.tap(&:close)

      # Convert specs to options. This is mostly key-value options,
      # unless the value is a boolean in which case treat as a flag.
      specs = specs.flat_map do |option, argument|
        next [] if argument == false # No flag.

        option_name = option.to_s.tr("_", "-")
        args = ["--#{option_name}"]
        args << argument if argument != true # It's a flag.
        args
      end

      max_time = hash_needed ? 600 : 25
      # `--head` prints the headers itself, so `--dump-header` would duplicate them.
      output_args = if head_only
        ["--head"]
      else
        ["--dump-header", "-", "--output", file.path]
      end
      output, _, status = curl_output(
        *specs, *output_args, "--location", url,
        use_homebrew_curl:,
        connect_timeout:   15,
        max_time:,
        retry_max_time:    max_time,
        user_agent:,
        referer:
      )

      parsed_output = parse_curl_output(output)
      responses = parsed_output[:responses]

      final_url = curl_response_last_location(responses)
      headers = {}
      if (response = responses.last).present?
        status_code = response[:status_code]
        headers = response[:headers]
      end
      etag = Array(headers["etag"]).last.to_s[ETAG_VALUE_REGEX, 1]
      content_length = headers["content-length"]

      if !head_only && status.success? && (file_path = file.path)
        file_hash = Digest::SHA256.file(file_path).hexdigest if hash_needed

        file_contents = read_text_content(file_path, Array(headers["content-type"]).last)
      end

      {
        url:,
        final_url:,
        exit_status:    status.exitstatus,
        status_code:,
        headers:,
        etag:,
        content_length:,
        file:           file_contents,
        file_hash:,
        responses:,
      }
    ensure
      file&.unlink
    end

    sig { params(file_path: String, content_type: T.nilable(String)).returns(T.nilable(String)) }
    module_function def read_text_content(file_path, content_type)
      # Only load file contents for text-based content comparison on small files.
      # Large binary files don't benefit from content comparison.
      max_read_size = 100 * 1024 * 1024
      return if File.size(file_path) > max_read_size

      open_args = {}

      # Try to get encoding from Content-Type header, then from a `<meta>` tag
      # outside comments in the first 1024 bytes as browsers do.
      charset = content_type[/;\s*charset\s*=\s*"?([^\s";]+)/i, 1] if content_type
      charset ||= File.binread(file_path, 1024)
                      .to_s
                      .gsub(/<!--.*?(?:-->|\z)/m, "")[/<meta[^>]*[\s;]charset\s*=\s*["']?([\w-]+)/i, 1]
      begin
        if charset
          encoding = Encoding.find(charset)
          # Content is compared with ASCII regexes, which raise on e.g. UTF-16.
          open_args[:encoding] = encoding if encoding.ascii_compatible?
        end
      rescue ArgumentError
        # Unknown charset
      end

      File.read(file_path, **open_args)
    end
    private_class_method :read_text_content
  end
end
