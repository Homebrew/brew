# typed: strict
# frozen_string_literal: true

require "json"
require "uri"

# Strategy for downloading a file whose URL has to be signed by an API first,
# as used by CDNs that only serve short-lived signed URLs.
#
# The signing request is described by additional `url` specs:
#
# * `sign_url:` the endpoint that returns the signed URL (required),
# * `data:` or `json:` the request body, sent as a form-encoded or JSON `POST`,
# * `sign_path:` the dotted path to the signed URL in the JSON response
#   (defaults to `url`),
# * `header:`, `cookies:` and `referer:` are reused for the signing request.
#
# Any `{{url}}` in a `data:` or `json:` string is replaced with the URL being
# downloaded, and in `sign_url:` with its form-encoded form, so it does not have
# to be repeated in the cask.
#
# The signing request does not follow redirects while declared headers are sent:
# curl withholds only `Authorization` and `Cookie` from another origin, so a
# custom credential would otherwise reach a redirect target.
#
# @api public
class UrlSignDownloadStrategy < CurlDownloadStrategy
  sig { override.params(timeout: T.nilable(T.any(Float, Integer))).void }
  def fetch(timeout: nil)
    # The base `fetch` drops or filters `meta[:headers]` when the unsigned `url`
    # redirects, but the signing endpoint still needs what the cask declared.
    sign_headers = @sign_headers || meta[:headers]&.dup
    @sign_headers = T.let(sign_headers, T.nilable(T::Array[String]))
    super
  end

  private

  sig {
    override.params(
      url:          String,
      resolved_url: String,
      timeout:      T.nilable(T.any(Float, Integer)),
    ).returns(T.nilable(SystemCommand::Result))
  }
  def _fetch(url:, resolved_url:, timeout:)
    deadline = Time.now + timeout if timeout

    signed_url = _signed_url(url, timeout:)

    begin
      cross_origin = !same_origin?(url, signed_url)
    rescue URI::Error
      details = "unusable signed URL: #{signed_url[0, 200]}"
      raise CurlDownloadStrategyError.new(url, details)
    end

    remaining = deadline - Time.now if deadline
    raise Timeout::Error, "Signing #{url} used up the download timeout" if remaining&.negative?

    ensure_no_insecure_redirect!(url:, resolved_url: signed_url)

    # Don't send the `url`'s caller-supplied headers to another origin, matching
    # what `fetch` does on redirect. Only for this download: retries reuse the
    # strategy, so later attempts need the headers back.
    download_headers = meta.delete(:headers) if cross_origin
    begin
      curl_download signed_url, to: temporary_path, try_partial: @try_partial, timeout: remaining
    ensure
      meta[:headers] = download_headers if download_headers
    end
  end

  sig { params(url: String, timeout: T.nilable(T.any(Float, Integer))).returns(String) }
  def _signed_url(url, timeout:)
    sign_url = meta.fetch(:sign_url) do
      raise ArgumentError, "UrlSignDownloadStrategy needs a `sign_url:` to sign #{url}"
    end
    sign_url = sign_url.gsub("{{url}}", URI.encode_www_form_component(url))

    args = T.let([*curl_fail_with_body_args, "--silent", "--show-error", "--location"], T::Array[String])
    args += ["--max-redirs", "0"] if @sign_headers&.any?

    if meta.key?(:json)
      json = _substitute_url(meta.fetch(:json), url).to_json
      args += ["--header", "Content-Type: application/json", "--data-raw", json]
    elsif meta.key?(:data)
      data = meta.fetch(:data)
      args += ["--request", "POST"] if data.empty?
      data.each do |key, value|
        value = _substitute_url(value, url)
        args += ["-d", URI.encode_www_form([[key, value]])]
      end
    end

    ohai "Fetching signed URL from #{sign_url}"

    download_headers = meta.delete(:headers)
    meta[:headers] = @sign_headers || []
    begin
      result = curl_output(*args, sign_url, timeout:, show_error: false)
    ensure
      meta.delete(:headers)
      meta[:headers] = download_headers if download_headers
    end

    body = result.stdout.to_s[0, 200]

    unless result.success?
      stderr = result.stderr.to_s[0, 200]
      details = "signing request failed: #{stderr}"
      details += " (#{body})" unless body.empty?
      raise CurlDownloadStrategyError.new(url, details)
    end

    signed_url = _signed_url_from_json(result.stdout)
    return signed_url if signed_url

    raise CurlDownloadStrategyError.new(url, "unexpected signing response: #{body}")
  end

  sig { params(value: T.untyped, url: String).returns(T.untyped) }
  def _substitute_url(value, url)
    case value
    when Hash then value.transform_values { |item| _substitute_url(item, url) }
    when Array then value.map { |item| _substitute_url(item, url) }
    when String then value.gsub("{{url}}", url)
    else value
    end
  end

  sig { params(body: String).returns(T.nilable(String)) }
  def _signed_url_from_json(body)
    json = JSON.parse(body)
    return unless json.is_a?(Hash)

    path = meta.fetch(:sign_path, "url").to_s.split(".")
    node = path.reduce(json) do |value, key|
      value.is_a?(Hash) ? value[key] : nil
    end

    node if node.is_a?(String) && !node.empty?
  rescue JSON::ParserError
    nil
  end
end
