# typed: strict
# frozen_string_literal: true

class CurlDownloadStrategy
  sig { params(timeout: T.nilable(T.any(Float, Integer))).returns([T.nilable(Time), Integer]) }
  def resolved_time_file_size(timeout: nil)
    _, _, time, file_size, = resolve_url_basename_time_file_size(url, timeout:)
    raise "Could not determine the file size of #{url}" if file_size.nil?

    [time, file_size]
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

  sig { params(url: String, resolved_url: String).void }
  def ensure_no_insecure_redirect!(url:, resolved_url:)
    return unless insecure_redirect?(url:, resolved_url:)

    error_message = "HTTPS to HTTP redirect detected and `$HOMEBREW_NO_INSECURE_REDIRECT` is set."
    $stderr.puts error_message unless quiet?
    raise CurlDownloadStrategyError.new(url, error_message)
  end
end
