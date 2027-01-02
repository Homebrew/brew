# typed: true
# frozen_string_literal: true

require "utils/curl"
require "utils/shared_audits"

RSpec.describe "Utils::Curl" do
  include Utils::Curl

  let(:details) do
    details = {
      normal:     {},
      cloudflare: {},
      incapsula:  {},
    }

    details[:normal][:no_cookie] = {
      url:            "https://www.example.com/",
      final_url:      nil,
      status_code:    "403",
      headers:        {
        "age"            => "123456",
        "cache-control"  => "max-age=604800",
        "content-type"   => "text/html; charset=UTF-8",
        "date"           => "Wed, 1 Jan 2020 01:23:45 GMT",
        "etag"           => "\"3147526947+ident\"",
        "expires"        => "Wed, 31 Jan 2020 01:23:45 GMT",
        "last-modified"  => "Wed, 1 Jan 2020 00:00:00 GMT",
        "server"         => "ECS (dcb/7EA2)",
        "vary"           => "Accept-Encoding",
        "x-cache"        => "HIT",
        "content-length" => "3",
      },
      etag:           "3147526947+ident",
      content_length: "3",
      file:           "...",
      file_hash:      nil,
    }

    details[:normal][:ok] = details[:normal][:no_cookie].deep_dup
    details[:normal][:ok][:status_code] = "200"

    details[:normal][:single_cookie] = details[:normal][:no_cookie].deep_dup
    details[:normal][:single_cookie][:headers]["set-cookie"] = "a_cookie=for_testing"

    details[:normal][:multiple_cookies] = details[:normal][:no_cookie].deep_dup
    details[:normal][:multiple_cookies][:headers]["set-cookie"] = [
      "first_cookie=for_testing",
      "last_cookie=also_for_testing",
    ]

    details[:normal][:blank_headers] = details[:normal][:no_cookie].deep_dup
    details[:normal][:blank_headers][:headers] = {}

    details[:cloudflare][:single_cookie] = {
      url:            "https://www.example.com/",
      final_url:      nil,
      status_code:    "403",
      headers:        {
        "date"            => "Wed, 1 Jan 2020 01:23:45 GMT",
        "content-type"    => "text/plain; charset=UTF-8",
        "content-length"  => "16",
        "x-frame-options" => "SAMEORIGIN",
        "referrer-policy" => "same-origin",
        "cache-control"   => "private, max-age=0, no-store, no-cache, must-revalidate, post-check=0, pre-check=0",
        "expires"         => "Thu, 01 Jan 1970 00:00:01 GMT",
        "expect-ct"       => "max-age=604800, report-uri=\"https://report-uri.cloudflare.com/cdn-cgi/beacon/expect-ct\"",
        "set-cookie"      => "__cf_bm=0123456789abcdef; path=/; expires=Wed, 31-Jan-20 01:23:45 GMT; " \
                             "domain=www.example.com; HttpOnly; Secure; SameSite=None",
        "server"          => "cloudflare",
        "cf-ray"          => "0123456789abcdef-IAD",
        "alt-svc"         => "h3=\":443\"; ma=86400, h3-29=\":443\"; ma=86400",
      },
      etag:           nil,
      content_length: "16",
      file:           "error code: 1020",
      file_hash:      nil,
    }

    details[:cloudflare][:multiple_cookies] = details[:cloudflare][:single_cookie].deep_dup
    details[:cloudflare][:multiple_cookies][:headers]["set-cookie"] = [
      "first_cookie=for_testing",
      "__cf_bm=abcdef0123456789; path=/; expires=Thu, 28-Apr-22 18:38:40 GMT; domain=www.example.com; HttpOnly; " \
      "Secure; SameSite=None",
      "last_cookie=also_for_testing",
    ]

    details[:cloudflare][:no_server] = details[:cloudflare][:single_cookie].deep_dup
    details[:cloudflare][:no_server][:headers].delete("server")

    details[:cloudflare][:wrong_server] = details[:cloudflare][:single_cookie].deep_dup
    details[:cloudflare][:wrong_server][:headers]["server"] = "nginx 1.2.3"

    # TODO: Make the Incapsula test data more realistic once we can find an
    #       example website to reference.
    details[:incapsula][:single_cookie_visid_incap] = details[:normal][:no_cookie].deep_dup
    details[:incapsula][:single_cookie_visid_incap][:headers]["set-cookie"] = "visid_incap_something=something"

    details[:incapsula][:single_cookie_incap_ses] = details[:normal][:no_cookie].deep_dup
    details[:incapsula][:single_cookie_incap_ses][:headers]["set-cookie"] = "incap_ses_something=something"

    details[:incapsula][:multiple_cookies_visid_incap] = details[:normal][:no_cookie].deep_dup
    details[:incapsula][:multiple_cookies_visid_incap][:headers]["set-cookie"] = [
      "first_cookie=for_testing",
      "visid_incap_something=something",
      "last_cookie=also_for_testing",
    ]

    details[:incapsula][:multiple_cookies_incap_ses] = details[:normal][:no_cookie].deep_dup
    details[:incapsula][:multiple_cookies_incap_ses][:headers]["set-cookie"] = [
      "first_cookie=for_testing",
      "incap_ses_something=something",
      "last_cookie=also_for_testing",
    ]

    details
  end
  let(:response_hash) do
    response_hash = {}

    response_hash[:ok] = {
      status_code: "200",
      status_text: "OK",
      headers:     {
        "cache-control"  => "max-age=604800",
        "content-type"   => "text/html; charset=UTF-8",
        "date"           => "Wed, 1 Jan 2020 01:23:45 GMT",
        "expires"        => "Wed, 31 Jan 2020 01:23:45 GMT",
        "last-modified"  => "Thu, 1 Jan 2019 01:23:45 GMT",
        "content-length" => "123",
      },
    }

    response_hash[:ok_no_status_text] = response_hash[:ok].deep_dup
    response_hash[:ok_no_status_text].delete(:status_text)

    response_hash[:ok_blank_header_value] = response_hash[:ok].deep_dup
    response_hash[:ok_blank_header_value][:headers]["range"] = ""

    response_hash[:redirection] = {
      status_code: "301",
      status_text: "Moved Permanently",
      headers:     {
        "cache-control"  => "max-age=604800",
        "content-type"   => "text/html; charset=UTF-8",
        "date"           => "Wed, 1 Jan 2020 01:23:45 GMT",
        "expires"        => "Wed, 31 Jan 2020 01:23:45 GMT",
        "last-modified"  => "Thu, 1 Jan 2019 01:23:45 GMT",
        "content-length" => "123",
        "location"       => location_urls[0],
      },
    }

    response_hash[:redirection1] = {
      status_code: "301",
      status_text: "Moved Permanently",
      headers:     {
        "cache-control"  => "max-age=604800",
        "content-type"   => "text/html; charset=UTF-8",
        "date"           => "Wed, 1 Jan 2020 01:23:45 GMT",
        "expires"        => "Wed, 31 Jan 2020 01:23:45 GMT",
        "last-modified"  => "Thu, 1 Jan 2019 01:23:45 GMT",
        "content-length" => "123",
        "location"       => location_urls[1],
      },
    }

    response_hash[:redirection2] = {
      status_code: "301",
      status_text: "Moved Permanently",
      headers:     {
        "cache-control"  => "max-age=604800",
        "content-type"   => "text/html; charset=UTF-8",
        "date"           => "Wed, 1 Jan 2020 01:23:45 GMT",
        "expires"        => "Wed, 31 Jan 2020 01:23:45 GMT",
        "last-modified"  => "Thu, 1 Jan 2019 01:23:45 GMT",
        "content-length" => "123",
        "location"       => location_urls[2],
      },
    }

    response_hash[:redirection_no_scheme] = {
      status_code: "301",
      status_text: "Moved Permanently",
      headers:     {
        "cache-control"  => "max-age=604800",
        "content-type"   => "text/html; charset=UTF-8",
        "date"           => "Wed, 1 Jan 2020 01:23:45 GMT",
        "expires"        => "Wed, 31 Jan 2020 01:23:45 GMT",
        "last-modified"  => "Thu, 1 Jan 2019 01:23:45 GMT",
        "content-length" => "123",
        "location"       => "//www.example.com/example/",
      },
    }

    response_hash[:redirection_root_relative] = {
      status_code: "301",
      status_text: "Moved Permanently",
      headers:     {
        "cache-control"  => "max-age=604800",
        "content-type"   => "text/html; charset=UTF-8",
        "date"           => "Wed, 1 Jan 2020 01:23:45 GMT",
        "expires"        => "Wed, 31 Jan 2020 01:23:45 GMT",
        "last-modified"  => "Thu, 1 Jan 2019 01:23:45 GMT",
        "content-length" => "123",
        "location"       => "/example/",
      },
    }

    response_hash[:redirection_parent_relative] = {
      status_code: "301",
      status_text: "Moved Permanently",
      headers:     {
        "cache-control"  => "max-age=604800",
        "content-type"   => "text/html; charset=UTF-8",
        "date"           => "Wed, 1 Jan 2020 01:23:45 GMT",
        "expires"        => "Wed, 31 Jan 2020 01:23:45 GMT",
        "last-modified"  => "Thu, 1 Jan 2019 01:23:45 GMT",
        "content-length" => "123",
        "location"       => "./example/",
      },
    }

    response_hash[:duplicate_header] = {
      status_code: "200",
      status_text: "OK",
      headers:     {
        "cache-control"  => "max-age=604800",
        "content-type"   => "text/html; charset=UTF-8",
        "date"           => "Wed, 1 Jan 2020 01:23:45 GMT",
        "expires"        => "Wed, 31 Jan 2020 01:23:45 GMT",
        "last-modified"  => "Thu, 1 Jan 2019 01:23:45 GMT",
        "content-length" => "123",
        "set-cookie"     => [
          "example1=first",
          "example2=second; Expires Wed, 31 Jan 2020 01:23:45 GMT",
          "example3=third",
        ],
      },
    }

    response_hash
  end
  let(:response_text) do
    response_text = {}

    ok_headers = response_hash[:ok][:headers]
    response_text[:ok] = <<~EOS
      HTTP/1.1 #{response_hash.dig(:ok, :status_code)} #{response_hash.dig(:ok, :status_text)}\r
      Cache-Control: #{ok_headers["cache-control"]}\r
      Content-Type: #{ok_headers["content-type"]}\r
      Date: #{ok_headers["date"]}\r
      Expires: #{ok_headers["expires"]}\r
      Last-Modified: #{ok_headers["last-modified"]}\r
      Content-Length: #{ok_headers["content-length"]}\r
      \r
    EOS

    response_text[:ok_no_status_text] = response_text[:ok].sub(" #{response_hash.dig(:ok, :status_text)}", "")
    response_text[:ok_blank_header_name] = response_text[:ok].sub(
      "#{ok_headers["date"]}\r\n",
      "#{ok_headers["date"]}\r\n: Test\r\n",
    )
    response_text[:ok_blank_header_value] = response_text[:ok].sub(
      "#{ok_headers["date"]}\r\n",
      "#{ok_headers["date"]}\r\nRange:\r\n",
    )

    redirect = response_hash[:redirection]
    response_text[:redirection] = response_text[:ok].sub(
      "HTTP/1.1 #{response_hash.dig(:ok, :status_code)} #{response_hash.dig(:ok, :status_text)}\r",
      "HTTP/1.1 #{redirect[:status_code]} #{redirect[:status_text]}\r\n" \
      "Location: #{redirect.dig(:headers, "location")}\r",
    )

    response_text[:redirection_to_ok] = "#{response_text[:redirection]}#{response_text[:ok]}"

    final_redirect = response_text[:redirection].sub(location_urls[0], location_urls[2])
    first_redirect = response_text[:redirection].sub(location_urls[0], location_urls[1])
    response_text[:redirections_to_ok] = <<~EOS
      #{final_redirect}
      #{first_redirect}
      #{response_text[:redirection]}
      #{response_text[:ok]}
    EOS

    cookies = response_hash[:duplicate_header][:headers]["set-cookie"]
    response_text[:duplicate_header] = response_text[:ok].sub(
      /\r\n\Z/,
      "Set-Cookie: #{cookies[0]}\r\nSet-Cookie: #{cookies[1]}\r\nSet-Cookie: #{cookies[2]}\r\n\r\n",
    )

    response_text
  end

  def location_urls
    %w[
      https://example.com/example/
      https://example.com/example1/
      https://example.com/example2/
    ]
  end

  describe "::curl_executable" do
    it "returns HOMEBREW_BREWED_CURL_PATH when `use_homebrew_curl` is `true`" do
      expect(curl_executable(use_homebrew_curl: true)).to eq(HOMEBREW_BREWED_CURL_PATH)
    end

    it "returns curl shim path when `use_homebrew_curl` is `false` or omitted" do
      curl_shim_path = HOMEBREW_SHIMS_PATH/"shared/curl"
      expect([curl_executable(use_homebrew_curl: false), curl_executable]).to all(eq(curl_shim_path))
    end
  end

  describe "::curl_path" do
    it "returns a curl path string" do
      expect(curl_path).to match(%r{[^/]+(?:/[^/]+)*})
    end
  end

  it "preserves tool selection and the result after a failed download" do
    selection_cache = write_test_file(HOMEBREW_CACHE/"tool-selection/curl", "cached selection")
    result = instance_double(SystemCommand::Result, success?: false, exit_status: 7)
    allow(self).to receive_messages(curl_version: Version.new("8.15.0"), system_command: result)

    expect([curl_with_workarounds("https://example.com/"), selection_cache.exist?]).to eq([result, true])
  end

  it "preserves tool selection when a download times out", :aggregate_failures do
    selection_cache = write_test_file(HOMEBREW_CACHE/"tool-selection/curl", "cached selection")
    allow(self).to receive(:curl_version).and_return(Version.new("8.15.0"))
    allow(self).to receive(:system_command).and_raise(Timeout::Error)

    expect { curl_with_workarounds("https://example.com/") }
      .to raise_error(Timeout::Error) { expect(selection_cache).to exist }
  end

  describe "::curl_with_workarounds" do
    test_each([16, 56]) do |exit_status|
      context "with exit status #{exit_status}" do
        before do
          allow(self).to receive(:curl_output).with("-V", use_homebrew_curl: false)
                                              .and_return(instance_double(SystemCommand::Result,
                                                                          stdout: "curl 7.59.0\nFeatures: HTTP2\n"))
          allow(self).to receive_messages(curl_version:   Version.new("7.59.0"),
                                          system_command: instance_double(
                                            SystemCommand::Result, success?: false, exit_status:
                                          ))
        end

        it "keeps secrets and output options on the HTTP/1.1 retry" do
          expect(self).to receive(:system_command).with(
            anything,
            hash_including(args: array_including("--http1.1"), secrets: ["test-token"], print_stdout: true,
                           print_stderr: true, debug: true, verbose: true),
          ).and_return(instance_double(SystemCommand::Result, success?: true))

          curl_with_workarounds("https://example.com/", secrets: ["test-token"], print_stdout: true,
                                                        print_stderr: true, debug: true, verbose: true)
        end
      end
    end

    it "checks the version of Homebrew's curl for `--retry` when using it" do
      stub_const("HOMEBREW_BREWED_CURL_PATH", write_test_file(mktmpdir/"curl", ""))
      allow(self).to receive(:curl_version) { |use_homebrew_curl:| Version.new(use_homebrew_curl ? "8.14" : "8.15") }
      expect(self).to receive(:system_command).with(anything, hash_including(args: array_including("--retry", "0")))
                                              .and_return(instance_double(SystemCommand::Result, success?: true))

      curl_with_workarounds("https://example.com/", use_homebrew_curl: true)
    end
  end

  describe "::curl_args" do
    include Context

    sig { returns(T::Array[String]) }
    let(:args) { ["foo"] }

    before { allow(self).to receive(:curl_version).and_return(Version.new("8.15.0")) }

    it "returns `--disable` as the first argument when HOMEBREW_CURLRC is not set" do
      # --disable must be the first argument according to "man curl"
      expect(curl_args(*args).first).to eq("--disable")
    end

    it "doesn't return `--disable` as the first argument when HOMEBREW_CURLRC is set but not a path" do
      ENV["HOMEBREW_CURLRC"] = "1"
      expect(curl_args(*args).first).not_to eq("--disable")
    end

    it "doesn't return `--config` when HOMEBREW_CURLRC is unset" do
      expect(curl_args(*args)).not_to include(a_string_starting_with("--config"))
    end

    it "returns `--config` when HOMEBREW_CURLRC is a valid path" do
      Tempfile.create do |tmpfile|
        path = tmpfile.path
        ENV["HOMEBREW_CURLRC"] = path
        # We still expect --disable
        expect([curl_args(*args).first, curl_args(*args).join(" ")])
          .to match(["--disable", include("--config #{path}")])
      end
    ensure
      ENV["HOMEBREW_CURLRC"] = nil
    end

    test_each([[123, "123"], [123.4, "123.4"], [123.4567, "123.457"]]) do |timeout, formatted|
      it "formats a connect timeout of #{timeout}" do
        expect(curl_args(*args, connect_timeout: timeout).join(" ")).to include("--connect-timeout #{formatted}")
      end

      it "formats a maximum time of #{timeout}" do
        expect(curl_args(*args, max_time: timeout).join(" ")).to include("--max-time #{formatted}")
      end
    end

    it "uses `--retry 3` when HOMEBREW_CURL_RETRIES is unset" do
      expect(curl_args(*args).join(" ")).to include("--retry 3")
    end

    it "uses the given value for `--retry` when HOMEBREW_CURL_RETRIES is set" do
      ENV["HOMEBREW_CURL_RETRIES"] = "10"
      expect(curl_args(*args).join(" ")).to include("--retry 10")
    end

    it "uses `--retry` when `:retries` is a positive Integer" do
      expect(curl_args(*args, retries: 5).join(" ")).to include("--retry 5")
    end

    test_each([["8.13.0", 5], ["8.14.0", 0], ["8.14.1", 0], ["8.15.0", 5]]) do |version, retries|
      it "uses `--retry #{retries}` for curl #{version}" do
        allow(self).to receive(:curl_version).with(use_homebrew_curl: false).and_return(Version.new(version))
        expect(curl_args(*args, retries: 5).join(" ")).to include("--retry #{retries}")
      end
    end

    it "uses `--retry 0` for curl 8.14 when `:retries` is 0" do
      allow(self).to receive(:curl_version).with(use_homebrew_curl: false).and_return(Version.new("8.14.1"))
      expect(curl_args(*args, retries: 0).join(" ")).to include("--retry 0")
    end

    it "checks the version of Homebrew's curl when using it" do
      stub_const("HOMEBREW_BREWED_CURL_PATH", write_test_file(mktmpdir/"curl", ""))
      allow(self).to receive(:curl_version) { |use_homebrew_curl:| Version.new(use_homebrew_curl ? "8.14" : "8.15") }
      expect(curl_args(*args, retries: 5, use_homebrew_curl: true).join(" ")).to include("--retry 0")
    end

    it "doesn't check the version of Homebrew's curl when it is missing" do
      stub_const("HOMEBREW_BREWED_CURL_PATH", mktmpdir/"curl")
      allow(self).to receive(:curl_version).with(use_homebrew_curl: true).and_raise(Errno::ENOENT)
      expect(curl_args(*args, retries: 5, use_homebrew_curl: true).join(" ")).to include("--retry 5")
    end

    it "doesn't use `--retry` when `:retries` is nil or a non-positive Integer" do
      expect([
        curl_args(*args, retries: nil).join(" "),
        curl_args(*args, retries: 0).join(" "),
        curl_args(*args, retries: -1).join(" "),
      ]).to all(exclude("--retry"))
    end

    it "uses `--retry-max-time` when `:retry_max_time` is Numeric" do
      expect([curl_args(*args, retry_max_time: 123).join(" "), curl_args(*args, retry_max_time: 123.4).join(" ")])
        .to all(include("--retry-max-time 123"))
    end

    it "uses `--show-error` when :show_error is `true`" do
      expect([curl_args(*args, show_error: true), curl_args(*args, show_error: false)])
        .to match([include("--show-error"), exclude("--show-error")])
    end

    it "uses `--cookie` with argument when :cookies is present" do
      expect(curl_args(*args, cookies: { "cookie_key" => "cookie_value" }).join(" "))
        .to include("--cookie cookie_key=cookie_value").and exclude("--cookie #{File::NULL}")
    end

    it "uses `--header` for a single header" do
      expect(curl_args(*args, header: "Accept: */*").join(" ")).to include("--header Accept: */*")
    end

    it "repeats `--header` for multiple headers" do
      expect(curl_args(*args, header: ["Accept: */*", "X-Requested-With: XMLHttpRequest"]).join(" "))
        .to include("--header Accept: */* --header X-Requested-With: XMLHttpRequest")
    end

    it "uses `--referer` when :referer is present" do
      expect(curl_args(*args, referer: "https://brew.sh").join(" ")).to include("--referer https://brew.sh")
    end

    it "doesn't use `--referer` when :referer is nil" do
      expect(curl_args(*args, referer: nil).join(" ")).not_to include("--referer")
    end

    it "omits `--user-agent` when `:user_agent` is `:curl`" do
      expect(curl_args(*args, user_agent: :curl).join(" ")).not_to include("--user-agent")
    end

    it "uses HOMEBREW_USER_AGENT_FAKE_SAFARI when `:user_agent` is `:browser` or `:fake`" do
      expect([curl_args(*args, user_agent: :browser).join(" "), curl_args(*args, user_agent: :fake).join(" ")])
        .to all(include("--user-agent #{HOMEBREW_USER_AGENT_FAKE_SAFARI}"))
    end

    it "uses HOMEBREW_USER_AGENT_CURL when `:user_agent` is `:default` or omitted" do
      expect([
        curl_args(*args, user_agent: :default).join(" "),
        curl_args(*args, user_agent: nil).join(" "),
        curl_args(*args).join(" "),
      ]).to all(include("--user-agent #{HOMEBREW_USER_AGENT_CURL}"))
    end

    it "uses provided user agent string when `:user_agent` is a `String`" do
      user_agent_string = "Lorem ipsum dolor sit amet"
      expect(curl_args(*args, user_agent: user_agent_string).join(" "))
        .to include("--user-agent #{user_agent_string}")
    end

    it "errors when `:user_agent` is not a String or supported Symbol", :aggregate_failures do
      expect { curl_args(*args, user_agent: :an_unsupported_symbol) }
        .to raise_error(TypeError, ":user_agent must be :browser/:fake, :default, :curl, or a String")
      expect { curl_args(*args, user_agent: 123) }.to raise_error(TypeError)
    end

    it "uses `--fail` unless `:show_output` is `true`", :aggregate_failures do
      expect(curl_args(*args, show_output: false).join(" ")).to include("--fail")
      expect(curl_args(*args, show_output: nil).join(" ")).to include("--fail")
      expect(curl_args(*args).join(" ")).to include("--fail")
      expect(curl_args(*args, show_output: true).join(" ")).not_to include("--fail")
    end

    it "uses `--progress-bar` outside of a `--verbose` context", :aggregate_failures do
      expect(curl_args(*args).join(" ")).to include("--progress-bar")
      with_context verbose: true do
        expect(curl_args(*args).join(" ")).not_to include("--progress-bar")
      end
    end

    context "when `EnvConfig.curl_verbose?` is `true`" do
      before do
        allow(Homebrew::EnvConfig).to receive(:curl_verbose?).and_return(true)
      end

      it "uses `--verbose`" do
        expect(curl_args(*args).join(" ")).to include("--verbose")
      end
    end

    context "when `EnvConfig.curl_verbose?` is `false`" do
      before do
        allow(Homebrew::EnvConfig).to receive(:curl_verbose?).and_return(false)
      end

      it "doesn't use `--verbose`" do
        expect(curl_args(*args).join(" ")).not_to include("--verbose")
      end
    end

    context "when `$stdout.tty?` is `false`" do
      before do
        allow($stdout).to receive(:tty?).and_return(false)
      end

      it "uses `--silent`" do
        expect(curl_args(*args).join(" ")).to include("--silent")
      end
    end

    context "when `$stdout.tty?` is `true`" do
      before do
        allow($stdout).to receive(:tty?).and_return(true)
      end

      it "doesn't use `--silent` outside of a `--quiet` context", :aggregate_failures do
        with_context quiet: false do
          expect(curl_args(*args).join(" ")).not_to include("--silent")
        end

        with_context quiet: true do
          expect(curl_args(*args).join(" ")).to include("--silent")
        end
      end
    end
  end

  describe "::url_protected_by_cloudflare?" do
    it "returns `true` when a URL is protected by Cloudflare" do
      expect([
        url_protected_by_cloudflare?(details[:cloudflare][:single_cookie]),
        url_protected_by_cloudflare?(details[:cloudflare][:multiple_cookies]),
      ]).to all(be(true))
    end

    it "returns `false` when a URL is not protected by Cloudflare", :aggregate_failures do
      expect(url_protected_by_cloudflare?(details[:cloudflare][:no_server])).to be(false)
      expect(url_protected_by_cloudflare?(details[:cloudflare][:wrong_server])).to be(false)
      expect(url_protected_by_cloudflare?(details[:normal][:no_cookie])).to be(false)
      expect(url_protected_by_cloudflare?(details[:normal][:ok])).to be(false)
      expect(url_protected_by_cloudflare?(details[:normal][:single_cookie])).to be(false)
      expect(url_protected_by_cloudflare?(details[:normal][:multiple_cookies])).to be(false)
    end

    it "returns `false` when response headers are blank" do
      expect(url_protected_by_cloudflare?(details[:normal][:blank_headers])).to be(false)
    end
  end

  describe "::url_protected_by_incapsula?" do
    it "returns `true` when a URL is protected by Cloudflare", :aggregate_failures do
      expect(url_protected_by_incapsula?(details[:incapsula][:single_cookie_visid_incap])).to be(true)
      expect(url_protected_by_incapsula?(details[:incapsula][:single_cookie_incap_ses])).to be(true)
      expect(url_protected_by_incapsula?(details[:incapsula][:multiple_cookies_visid_incap])).to be(true)
      expect(url_protected_by_incapsula?(details[:incapsula][:multiple_cookies_incap_ses])).to be(true)
    end

    it "returns `false` when a URL is not protected by Incapsula", :aggregate_failures do
      expect(url_protected_by_incapsula?(details[:normal][:no_cookie])).to be(false)
      expect(url_protected_by_incapsula?(details[:normal][:ok])).to be(false)
      expect(url_protected_by_incapsula?(details[:normal][:single_cookie])).to be(false)
      expect(url_protected_by_incapsula?(details[:normal][:multiple_cookies])).to be(false)
    end

    it "returns `false` when response headers are blank" do
      expect(url_protected_by_incapsula?(details[:normal][:blank_headers])).to be(false)
    end
  end

  describe "::curl_version" do
    let(:version_probe) do
      receive(:curl_with_workarounds).with("-V", print_stderr: false, show_output: true, retries: nil)
    end

    before do
      ENV.delete("HOMEBREW_CURL_VERSION")
    end

    context "for the same executable without probing curl" do
      before do
        ENV["HOMEBREW_CURL"] = "/usr/bin/curl"
        ENV["HOMEBREW_CURL_VERSION"] = "8.7.1"
        ENV["HOMEBREW_CURL_VERSION_PATH"] = "/usr/bin/curl"
      end

      it "reuses the Bash version" do
        allow(self).to receive(:curl_path).and_return("/usr/bin/curl")
        allow(self).to receive(:curl_with_workarounds).and_raise("Unexpected version probe")

        expect(curl_version).to eq(Version.new("8.7.1"))
      end
    end

    context "with a different curl executable" do
      before do
        ENV["HOMEBREW_CURL"] = "/another/curl"
        ENV["HOMEBREW_CURL_VERSION"] = "8.7.1"
        ENV["HOMEBREW_CURL_VERSION_PATH"] = "/usr/bin/curl"
        allow(self).to receive(:curl_path).and_return("/another/curl")
        allow(self).to version_probe.and_return(
          instance_double(SystemCommand::Result, success?: true, stdout: "curl 8.8.0"),
        )
      end

      it "probes it instead of reusing the previous version" do
        expect(curl_version).to eq(Version.new("8.8.0"))
      end
    end

    it "ignores malformed version data from the environment" do
      ENV["HOMEBREW_CURL_VERSION"] = "invalid version"
      allow(self).to version_probe.and_return(
        instance_double(SystemCommand::Result, success?: true, stdout: "curl 8.8.0"),
      )

      expect(curl_version).to eq(Version.new("8.8.0"))
    end

    context "when the version probe fails and preserves the error" do
      let!(:selection_cache) { write_test_file(HOMEBREW_CACHE/"tool-selection/curl", "cached selection") }

      it "invalidates selection" do
        error = ErrorDuringExecution.new(["curl", "-V"], status: 127)
        result = instance_double(SystemCommand::Result, success?: false, stdout: "")
        allow(result).to receive(:assert_success!).and_raise(error)
        allow(self).to version_probe.and_return(result)

        expect { curl_version }.to raise_error(error).and change(selection_cache, :exist?).from(true).to(false)
      end
    end

    it "invalidates selection when the version probe returns malformed output" do
      selection_cache = write_test_file(HOMEBREW_CACHE/"tool-selection/curl", "cached selection")
      result = instance_double(SystemCommand::Result, success?: true, stdout: "invalid version", assert_success!: nil)
      allow(self).to version_probe.and_return(result)

      expect { curl_version }.to raise_error(SystemExit).and change(selection_cache, :exist?).from(true).to(false)
    end

    it "returns a curl version string" do
      expect(curl_version).to match(/^v?\d+(?:\.\d+)+$/)
    end

    it "only runs the curl subprocess on the first call", :aggregate_failures do
      allow(self).to receive(:curl_path).and_return("/usr/bin/curl")
      expect(self).to receive(:curl_with_workarounds).once.and_return(
        instance_double(SystemCommand::Result, success?: true, stdout: "curl 8.7.1 (x86_64-apple-darwin)"),
      )
      2.times { expect(curl_version).to eq(Version.new("8.7.1")) }
    end

    it "probes an uncached version without checking it for `--retry`" do
      allow(self).to receive_messages(curl_path:      "/usr/bin/curl",
                                      system_command: instance_double(
                                        SystemCommand::Result, success?: true, stdout: "curl 8.14.1"
                                      ))
      expect(curl_version).to eq(Version.new("8.14.1"))
    end

    context "when clearing the executable cache" do
      before do
        allow(self).to receive(:curl_path).and_return("/usr/bin/curl")
        allow(self).to version_probe.and_return(
          instance_double(SystemCommand::Result, success?: true, stdout: "curl 8.7.1"),
          instance_double(SystemCommand::Result, success?: true, stdout: "curl 8.8.0"),
        )
      end

      it "discards the version" do
        curl_version
        clear_path_cache

        expect(curl_version).to eq(Version.new("8.8.0"))
      end
    end
  end

  describe "::curl_supports_fail_with_body?" do
    it "returns `true` if curl version is 7.76.0 or higher", :aggregate_failures do
      allow_any_instance_of(Utils::Curl).to receive(:curl_version).and_return(Version.new("7.76.0"))
      expect(curl_supports_fail_with_body?).to be(true)

      allow_any_instance_of(Utils::Curl).to receive(:curl_version).and_return(Version.new("7.76.1"))
      expect(curl_supports_fail_with_body?).to be(true)
    end

    it "returns `false` if curl version is lower than 7.76.0" do
      allow_any_instance_of(Utils::Curl).to receive(:curl_version).and_return(Version.new("7.75.0"))
      expect(curl_supports_fail_with_body?).to be(false)
    end
  end

  describe "setup_curl_args in utils/curl.sh" do
    def setup_curl_args_output
      SystemCommand.run!("/bin/bash", args: [
        "-c", 'source "$1"; setup_curl_args; printf "%s\0" "${CURL_DISABLE_CURLRC_ARGS[@]}"',
        "--", HOMEBREW_LIBRARY_PATH/"utils/curl.sh"
      ]).stdout.split("\0")
    end

    test_each([
      [nil, nil, nil, nil, %w[-q --retry 3]],
      ["", "", "", "", %w[-q --retry 3]],
      ["1", "10", "1", nil, %w[--retry 10 --verbose]],
      ["/path with spaces/\n--insecure", "0", nil, nil, ["-q", "--config", "/path with spaces/\n--insecure"]],
      [nil, "-1", nil, nil, %w[-q]],
      *%w[false NO off nil 0].map { |value| [nil, nil, value, value, %w[-q --retry 3]] },
      ["1", "0", nil, "1", %w[--proto-redir =https]],
      ["1", "0", nil, "yes", %w[--proto-redir =https]],
      [nil, nil, "1", "1", %w[-q --retry 3 --verbose --proto-redir =https]],
    ]) do |curlrc, retries, verbose, no_insecure_redirect, expected|
      it "handles curlrc=#{curlrc.inspect}, retries=#{retries.inspect}, verbose=#{verbose.inspect}, " \
         "no_insecure_redirect=#{no_insecure_redirect.inspect}" do
        ENV.update({
          "HOMEBREW_CURLRC"               => curlrc,
          "HOMEBREW_CURL_RETRIES"         => retries,
          "HOMEBREW_CURL_VERBOSE"         => verbose,
          "HOMEBREW_NO_INSECURE_REDIRECT" => no_insecure_redirect,
          "HOMEBREW_CURL_VERSION"         => nil,
        })
        expect(setup_curl_args_output).to eq(expected)
      end
    end

    test_each([["8.13.0", "3"], ["8.14.0", "0"], ["8.14.1", "0"], ["8.15.0", "3"]]) do |curl_version, retries|
      it "uses `--retry #{retries}` for curl #{curl_version}" do
        ENV.update({ "HOMEBREW_CURL_RETRIES" => nil, "HOMEBREW_CURL_VERSION" => curl_version })
        expect(setup_curl_args_output.join(" ")).to include("--retry #{retries}")
      end
    end

    it "uses `--retry 0` for curl 8.14 when retries are disabled" do
      ENV.update({ "HOMEBREW_CURL_RETRIES" => "0", "HOMEBREW_CURL_VERSION" => "8.14.1" })
      expect(setup_curl_args_output.join(" ")).to include("--retry 0")
    end
  end

  describe "::curl_supports_tls13?" do
    context "if curl command is successful" do
      before do
        ENV["HOMEBREW_CURLRC"] = "/path with spaces/curlrc"
        ENV["HOMEBREW_CURL_RETRIES"] = "10"
        ENV["HOMEBREW_CURL_VERBOSE"] = "1"
        allow(self).to receive(:curl_version).and_return(Version.new("8.15.0"))
      end

      it "returns `true`" do
        allow(SystemCommand).to receive(:quiet_system)
          .with(curl_executable, args: curl_args("--tlsv1.3", "--head", "https://brew.sh/"))
          .and_return(true)

        expect(curl_supports_tls13?).to be(true)
      end
    end

    it "returns `false` if curl command is not successful" do
      allow(SystemCommand).to receive(:quiet_system).and_return(false)
      expect(curl_supports_tls13?).to be(false)
    end
  end

  describe "::no_insecure_redirect_curl_args" do
    before do
      allow(Homebrew::EnvConfig).to receive(:no_insecure_redirect?).and_return(true)
    end

    it "only allows HTTPS redirects for redirect-following calls" do
      expect(no_insecure_redirect_curl_args(["--location", "http://example.com/example.tar.gz"]))
        .to eq(["--proto-redir", "=https", "--location", "http://example.com/example.tar.gz"])
    end

    it "drops custom redirect protocol arguments" do
      expect(no_insecure_redirect_curl_args(["--location", "--proto-redir", "=all",
                                             "https://example.com/example.tar.gz"]))
        .to eq(["--proto-redir", "=https", "--location", "https://example.com/example.tar.gz"])
    end

    it "drops custom redirect protocol arguments in assignment form" do
      expect(no_insecure_redirect_curl_args(["--location", "--proto-redir=all",
                                             "https://example.com/example.tar.gz"]))
        .to eq(["--proto-redir", "=https", "--location", "https://example.com/example.tar.gz"])
    end
  end

  describe "::curl_output" do
    test_each([
      ["7.41.0", [], ""],
      ["7.54.1", [], ""],
      ["7.55.0", %w[--header @-], "Authorization: token test-token\nAuthorization: Bearer test-bearer\n" \
                                  "Authorization: Basic test-basic\n"],
    ]) do |version, header_args, input|
      context "with curl 7.55 or newer (#{version})" do
        let(:command_call) do
          receive(:system_command).with(
            /curl/,
            hash_including(
              args:    curl_args("https://example.com/", *header_args, show_output: true),
              input:,
              secrets: ["test-token"],
            ),
          ).and_return(instance_double(SystemCommand::Result, success?: true))
        end

        it "only passes private authorisation headers" do
          allow(self).to receive(:curl_version).and_return(Version.new(version))
          expect(self).to command_call

          curl_output("https://example.com/", "--header", "Authorization: token test-token",
                      "--header", "Authorization: Bearer test-bearer", "--header", "Authorization: Basic test-basic",
                      secrets: ["test-token"])
        end
      end
    end

    test_each([
      ["7.54.1", "7.55.0", [], "", nil],
      ["7.55.0", "7.54.1", %w[--header @-], "Authorization: token test-token\n", nil],
      ["7.54.1", "7.55.0", [], "", 16],
      ["7.55.0", "7.54.1", %w[--header @-], "Authorization: token test-token\n", 16],
      ["7.54.1", "7.55.0", [], "", 56],
      ["7.55.0", "7.54.1", %w[--header @-], "Authorization: token test-token\n", 56],
    ]) do |version, system_version, header_args, input, exit_status|
      context "with brewed curl #{version}, system curl #{system_version} and exit status #{exit_status.to_i}" do
        before do
          ENV["HOMEBREW_CURL"] = "/usr/bin/curl"
          ENV["HOMEBREW_CURL_VERSION_PATH"] = "/usr/bin/curl"
          allow(self).to receive(:curl_path).and_return("/usr/bin/curl")
          ENV["HOMEBREW_CURL_VERSION"] = system_version
          prefix = HOMEBREW_CELLAR/"curl/#{version}_1"
          write_test_file(prefix/"bin/curl", "")
          (HOMEBREW_PREFIX/"opt").mkpath
          (HOMEBREW_PREFIX/"opt/curl").make_symlink(prefix)
          stub_const("HOMEBREW_BREWED_CURL_PATH", HOMEBREW_PREFIX/"opt/curl/bin/curl")

          if exit_status
            allow(self).to receive(:system_command).with(
              HOMEBREW_BREWED_CURL_PATH, hash_including(args: array_including("-V"))
            ).and_return(instance_double(SystemCommand::Result, success?: true,
                                                                stdout:   "curl #{version}\nFeatures: HTTP2\n"))
            allow(self).to receive(:system_command).with(
              HOMEBREW_BREWED_CURL_PATH,
              hash_including(args: curl_args("https://example.com/", *header_args, show_output: true), input:),
            ).and_return(instance_double(SystemCommand::Result, success?: false, exit_status:))
          end
        end

        it "uses the brewed curl version to select header arguments" do
          expect(self).to receive(:system_command).with(
            HOMEBREW_BREWED_CURL_PATH,
            hash_including(
              args:  curl_args("https://example.com/", *(exit_status ? ["--http1.1"] : []), *header_args,
                               show_output: true),
              input:,
            ),
          ).and_return(instance_double(SystemCommand::Result, success?: true))

          curl_output("https://example.com/", header: "Authorization: token test-token", use_homebrew_curl: true)
        end
      end
    end

    context "with older curl" do
      before { allow(self).to receive(:curl_version).and_return(Version.new("7.41.0")) }

      it "keeps anonymous registry authentication" do
        expect(self).to receive(:system_command).with(
          /curl/,
          hash_including(
            args:  curl_args("https://ghcr.io/", header: "Authorization: Bearer QQ==", show_output: true),
            input: "",
          ),
        ).and_return(instance_double(SystemCommand::Result, success?: true))

        curl_output("https://ghcr.io/", header: "Authorization: Bearer QQ==")
      end
    end

    context "with an HTTP/1.1 fallback" do
      before do
        allow(self).to receive(:curl_version).and_return(Version.new("7.55.0"))
        allow(self).to receive(:system_command).with(
          /curl/,
          hash_including(
            args:  curl_args("https://example.com/", "--header", "@-", show_output: true),
            input: "authorization: token test-token\n",
          ),
        ).and_return(instance_double(SystemCommand::Result, success?: false, exit_status: 16))
      end

      it "passes header options through standard input again" do
        expect(self).to receive(:system_command).with(
          /curl/,
          hash_including(
            args:  curl_args("https://example.com/", "--http1.1", "--header", "@-", show_output: true),
            input: "authorization: token test-token\n",
          ),
        ).and_return(instance_double(SystemCommand::Result, success?: true))

        curl_output("https://example.com/", header: "authorization: token test-token")
      end
    end

    test_each([
      ["7.41.0", "Authorization: token test-token", [], ""],
      ["7.54.1", "Authorization: Basic test-token", [], ""],
      ["7.54.1", "Authorization: Bearer QQ==", ["--header", "Authorization: Bearer QQ=="], ""],
      ["7.55.0", 'Authorization: token "test\\token', %w[--header @-], 'Authorization: token "test\\token'],
    ]) do |version, header, header_args, input|
      it "selects the Bash header input for #{header.inspect} with curl #{version}" do
        ENV["HOMEBREW_CURL_VERSION"] = version
        ENV["TEST_CURL_HEADER"] = header

        expect(SystemCommand.run!("/bin/bash", args: [
          "-c", 'source "$1"; source "$2"; setup_curl_header "$TEST_CURL_HEADER"; ' \
                'printf "%s\0" "${CURL_HEADER_ARGS[@]}" "$CURL_HEADER_INPUT"',
          "--", HOMEBREW_LIBRARY_PATH/"utils.sh", HOMEBREW_LIBRARY_PATH/"utils/curl.sh"
        ]).stdout).to eq("#{[*header_args, input].join("\0")}\0")
      end
    end

    context "with HTTPS redirects" do
      before { allow(Homebrew::EnvConfig).to receive(:no_insecure_redirect?).and_return(true) }

      let(:command_call) do
        receive(:system_command)
          .with(/curl/, hash_including(args: array_including("--proto-redir", "=https")))
          .and_return(
            instance_double(SystemCommand::Result, success?: true, stdout: ""),
          )
      end

      it "enforces the policy before running curl" do
        allow(self).to receive(:curl_version).and_return(Version.new("8.15.0"))
        expect(self).to command_call

        curl_output("--location", "https://example.com/example.tar.gz")
      end
    end

    context "with deferred environment placeholders" do
      let(:url) do
        ENV.clear_sensitive_environment_for_eval! do
          "https://example.com/example.tar.gz?private_token=#{ENV.fetch("HOMEBREW_PRIVATE_TOKEN", nil)}"
        end
      end

      before do
        ENV["HOMEBREW_PRIVATE_TOKEN"] = "glpat-secret"
        allow(self).to receive(:curl_version).and_return(Version.new("8.15.0"))
      end

      it "leaves the placeholders unexpanded" do
        expect(self).to receive(:system_command).with(/curl/, hash_including(args: array_including(url))).and_return(
          instance_double(SystemCommand::Result, success?: true, stdout: ""),
        )

        curl_output(url)
      end
    end
  end

  describe "::curl_http_content_headers_and_checksum" do
    def curl_args_for(**options)
      args = T.let([], T::Array[String])
      allow(self).to receive(:curl_output) do |*arguments, **_options|
        args = arguments
        ["", "", instance_double(Process::Status, success?: false, exitstatus: 0)]
      end
      curl_http_content_headers_and_checksum("https://brew.sh/", **options)
      args
    end

    it "requests headers only when `head_only` is set" do
      expect(curl_args_for(head_only: true)).to include("--head")
    end

    it "does not write the body to a file when `head_only` is set" do
      expect(curl_args_for(head_only: true)).not_to include("--output")
    end

    it "does not combine `--dump-header` with `--head`" do
      expect(curl_args_for(head_only: true)).not_to include("--dump-header")
    end

    it "downloads the body when `head_only` is not set" do
      expect(curl_args_for(head_only: false)).to include("--output")
    end

    it "passes URL specs to curl as options" do
      expect(curl_args_for(specs: { max_filesize: "100" }).first(2)).to eq(["--max-filesize", "100"])
    end

    context "with a repeated header" do
      let(:output) do
        "HTTP/1.1 301 Moved Permanently\r\n" \
          "Location: https://brew.sh/a\r\n" \
          "Location: https://brew.sh/b\r\n" \
          "\r\n" \
          "HTTP/1.1 200 OK\r\n" \
          "ETag: \"aaa\"\r\n" \
          "ETag: \"bbb\"\r\n" \
          "\r\n"
      end

      it "uses the last value" do
        allow(self).to receive(:curl_output)
          .and_return([output, "", instance_double(Process::Status, success?: false, exitstatus: 0)])

        response = curl_http_content_headers_and_checksum("https://brew.sh/", head_only: true)
        expect(response).to include(etag: "bbb", final_url: "https://brew.sh/b")
      end
    end

    describe "body encoding" do
      def body_encoding_for(body, content_type: "text/html")
        allow(self).to receive(:curl_output) do |*arguments, **_options|
          File.binwrite(arguments.drop_while { |argument| argument != "--output" }.fetch(1), body)
          ["HTTP/1.1 200 OK\r\nContent-Type: #{content_type}\r\n\r\n", "",
           instance_double(Process::Status, success?: true, exitstatus: 0)]
        end
        curl_http_content_headers_and_checksum("https://brew.sh/")[:file].encoding
      end

      it "uses the charset from the `Content-Type` header" do
        expect(body_encoding_for("", content_type: "text/html; charset=Shift_JIS")).to eq(Encoding::Shift_JIS)
      end

      it "parses a quoted `Content-Type` header charset case-insensitively" do
        expect(body_encoding_for("", content_type: 'text/html; Charset="Shift_JIS"')).to eq(Encoding::Shift_JIS)
      end

      it "guesses the charset from a `<meta http-equiv>` tag" do
        body = '<META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=iso-8859-1">'
        expect(body_encoding_for(body)).to eq(Encoding::ISO_8859_1)
      end

      it "guesses the charset from a `<meta charset>` tag" do
        expect(body_encoding_for('<meta charset="Shift_JIS">')).to eq(Encoding::Shift_JIS)
      end

      it "ignores attributes that only end in `charset`" do
        expect(body_encoding_for('<meta data-charset="Shift_JIS"><meta charset="UTF-8">')).to eq(Encoding::UTF_8)
      end

      it "ignores `<meta>` tags in HTML comments" do
        expect(body_encoding_for('<!-- <meta charset="Shift_JIS"> --><meta charset="UTF-8">')).to eq(Encoding::UTF_8)
      end

      it "prefers the `Content-Type` header charset to a `<meta>` tag" do
        body = '<meta charset="Shift_JIS">'
        expect(body_encoding_for(body, content_type: "text/html; charset=ISO-8859-1")).to eq(Encoding::ISO_8859_1)
      end

      it "ignores a `<meta>` tag after the first 1024 bytes" do
        body = "#{" " * 1024}<meta charset=\"Shift_JIS\">"
        expect(body_encoding_for(body)).to eq(Encoding.default_external)
      end

      it "ignores charsets that are not ASCII-compatible" do
        expect(body_encoding_for('<meta charset="UTF-16">')).to eq(Encoding.default_external)
      end
    end
  end

  describe "::curl_check_http_content" do
    let(:response) do
      {
        url:            "https://brew.sh/",
        final_url:      nil,
        exit_status:    0,
        status_code:    "200",
        headers:        {},
        etag:           nil,
        content_length: nil,
        file:           nil,
        file_hash:      nil,
        responses:      [],
      }
    end

    # Returns the recorded `head_only` of each fetch; responses are used in turn.
    def record_head_only(*responses)
      recorded = []
      allow(self).to receive(:curl_http_content_headers_and_checksum) do |_url, **options|
        recorded << options[:head_only]
        responses[[recorded.length - 1, responses.length - 1].min]
      end
      recorded
    end

    it "requests headers only for an HTTPS URL" do
      recorded = record_head_only(response)
      curl_check_http_content("https://brew.sh/", "homepage URL")
      expect(recorded).to eq([true])
    end

    it "downloads the body for an HTTP URL, which needs it for comparison" do
      recorded = record_head_only(response)
      curl_check_http_content("http://brew.sh/", "homepage URL")
      expect(recorded).to all(be_falsey)
    end

    it "retries as a `GET` when the server rejects `HEAD`" do
      recorded = record_head_only(response.merge(status_code: "405"), response)
      curl_check_http_content("https://brew.sh/", "homepage URL")
      expect(recorded).to eq([true, false])
    end

    it "reports the problem from the `GET` when the server rejects `HEAD`" do
      record_head_only(response.merge(status_code: "405"), response.merge(status_code: "500"))
      expect(curl_check_http_content("https://brew.sh/", "homepage URL"))
        .to include("HTTP status code 500")
    end

    # The request may have reached the server, so `HEAD` could be why it failed.
    test_each([28, 52, 56]) do |exit_status|
      it "retries as a `GET` when `HEAD` failed with exit status #{exit_status}" do
        recorded = record_head_only(response.merge(status_code: nil, exit_status:), response)
        curl_check_http_content("https://brew.sh/", "homepage URL")
        expect(recorded).to eq([true, false])
      end
    end

    # These happen before the request is sent.
    test_each([6, 7]) do |exit_status|
      it "does not retry as a `GET` when `HEAD` failed with exit status #{exit_status}" do
        recorded = record_head_only(response.merge(status_code: nil, exit_status:))
        curl_check_http_content("https://brew.sh/", "homepage URL")
        expect(recorded).to eq([true])
      end
    end

    it "still reports an unreachable URL when the `GET` retry also fails" do
      record_head_only(response.merge(status_code: nil, exit_status: 28))
      expect(curl_check_http_content("https://brew.sh/", "homepage URL"))
        .to include("is not reachable")
    end

    it "reports a missing GitHub homepage that the API cannot find either" do
      record_head_only(response.merge(status_code: "404"))
      ENV["HOMEBREW_GITHUB_API_TOKEN"] = "test-token"
      allow(SharedAudits).to receive(:github_repo_data).with("Homebrew", "missing").and_return(nil)

      expect(curl_check_http_content("https://github.com/Homebrew/missing", SharedAudits::URL_TYPE_HOMEPAGE))
        .to eq("Unable to find homepage")
    end

    test_each([nil, ""]) do |body|
      it "skips strict length comparison when the HTTP body is #{body.inspect}" do
        record_head_only(response.merge(file: "content", file_hash: "https"),
                         response.merge(file: body, file_hash: "http"))
        expect(curl_check_http_content("http://brew.sh/", "homepage URL", check_content: true, strict: true))
          .to be_nil
      end
    end

    it "matches the same content declared in different charsets" do
      body = "<p>café</p>"
      allow(self).to receive(:curl_http_content_headers_and_checksum) do |url, **_options|
        if url.start_with?("https:")
          response.merge(final_url: url, file: body, file_hash: "https")
        else
          response.merge(file: body.encode(Encoding::ISO_8859_1), file_hash: "http")
        end
      end
      expect(curl_check_http_content("http://brew.sh/", "homepage URL", check_content: true))
        .to eq("The homepage URL http://brew.sh/ should use HTTPS rather than HTTP")
    end

    it "compares content in a charset that cannot be converted to UTF-8" do
      body = "<p>caf\xE9</p>".b.force_encoding("Windows-1258")
      allow(self).to receive(:curl_http_content_headers_and_checksum) do |url, **_options|
        response.merge(final_url: url, file: body, file_hash: url)
      end
      expect { curl_check_http_content("http://brew.sh/", "homepage URL", check_content: true) }.not_to raise_error
    end

    it "tries the next user agent when the HTTPS counterpart times out" do
      requests = []
      allow(self).to receive(:curl_http_content_headers_and_checksum) do |url, **options|
        requests << [url, options[:user_agent]]
        raise Timeout::Error if options[:user_agent] == :browser

        response
      end

      curl_check_http_content("http://brew.sh/", "homepage URL", user_agents: [:browser, :default])

      expect(requests).to eq([["https://brew.sh/", :browser], ["https://brew.sh/", :default],
                              ["http://brew.sh/", :default]])
    end

    it "retries a `GET` that receives nothing until `HOMEBREW_CURL_RETRIES` is reached" do
      ENV["HOMEBREW_CURL_RETRIES"] = "2"
      recorded = record_head_only(response.merge(status_code: nil, exit_status: 52))
      curl_check_http_content("https://brew.sh/", "homepage URL")
      expect(recorded).to eq([true, false, false])
    end

    it "accepts a GitHub homepage that is only visible through the API", :aggregate_failures do
      ENV["HOMEBREW_GITHUB_API_TOKEN"] = "token"
      record_head_only(response.merge(status_code: "404"))
      expect(SharedAudits).to receive(:github_repo_data).with("Homebrew", "private").and_return({ "private" => true })

      expect(curl_check_http_content("https://github.com/Homebrew/private", "homepage URL")).to be_nil
    end

    it "reports an HTTPS URL that redirects back to HTTP" do
      ENV["HOMEBREW_NO_INSECURE_REDIRECT"] = "1"
      record_head_only(response.merge(final_url: "http://brew.sh/"))
      expect(curl_check_http_content("https://brew.sh/", "homepage URL"))
        .to eq("The homepage URL https://brew.sh/ redirects back to HTTP")
    end

    context "with different content over HTTP and HTTPS in strict mode" do
      def problem_for(http:, https:)
        allow(self).to receive(:curl_http_content_headers_and_checksum) do |url, **_options|
          if url.start_with?("https:")
            response.merge(final_url: url, file: https, file_hash: "https")
          else
            response.merge(file: http, file_hash: "http")
          end
        end
        curl_check_http_content("http://brew.sh/", "homepage URL", check_content: true, strict: true)
      end

      it "suggests verifying HTTPS when the content lengths are within 10% of each other" do
        expect(problem_for(http: "a" * 100, https: "b" * 105)).to eq(
          "The homepage URL http://brew.sh/ may be able to use HTTPS rather than HTTP. " \
          "Please verify it in a browser.",
        )
      end

      it "reports nothing when the content lengths differ by more than 10%" do
        expect(problem_for(http: "a" * 100, https: "b" * 200)).to be_nil
      end
    end
  end

  describe "::curl_download" do
    def url = "https://example.com/download.zip"
    let(:destination) { mktmpdir/"download.zip.incomplete" }
    let(:write_error) do
      ErrorDuringExecution.new(["curl", url], status: 23,
                                              output: [[:stderr, "curl: (23) Failed writing received data"]])
    end

    before do
      destination.write("partial")
      allow(self).to receive(:curl).and_raise(write_error)
    end

    it "identifies the destination and suggests checking disk space and permissions" do
      expect { curl_download(url, to: destination) }.to raise_error(DownloadWriteError, <<~EOS)
        Could not write download to #{destination}
        Check that the destination has enough free disk space and is writable.
        curl: (23) Failed writing received data
      EOS
    end

    it "preserves the partial download after a write failure" do
      begin
        curl_download(url, to: destination)
      rescue RuntimeError
        nil
      end

      expect(destination.read).to eq("partial")
    end

    it "preserves the original error as the cause", :aggregate_failures do
      expect { curl_download(url, to: destination) }.to raise_error(DownloadWriteError) { |error|
        expect(error.cause).to eq(write_error)
      }
    end

    it "propagates network failures unchanged", :aggregate_failures do
      network_error = ErrorDuringExecution.new(["curl", url], status: 7)
      allow(self).to receive(:curl).and_raise(network_error)

      expect { curl_download(url, to: destination) }.to raise_error { |error|
        expect(error).to equal(network_error)
      }
    end

    it "keeps the resume probe's headers off stdout" do
      allow(self).to receive(:curl)
      expect(self).to receive(:curl_headers)
        .with(any_args, hash_excluding(:print_stdout))
        .and_return({ responses: [] })

      curl_download(url, to: destination, try_partial: true)
    end

    it "downloads from the start when the resume probe fails" do
      allow(self).to receive(:curl_headers).and_raise(ErrorDuringExecution.new(["curl", url], status: 22))
      expect(self).to receive(:curl)
        .with("--remote-time", "--output", destination.to_s, "--location", url, kind_of(Hash))
        .and_return(nil)

      curl_download(url, to: destination, try_partial: true)
    end
  end

  describe "curl request deadlines" do
    def url = "https://example.com/download.zip"
    let(:start_time) { Time.at(1_700_000_000) }
    let(:result) do
      instance_double(SystemCommand::Result, success?: true, stdout: "HTTP/1.1 200 OK\r\n\r\n")
    end

    before do
      allow(Time).to receive(:now).and_return(start_time)
      allow(self).to receive(:curl_version).and_return(Version.new("8.10"))
    end

    context "when an unexpected EOF requires an HTTP/1.1 retry" do
      def stub_retry_after(elapsed)
        allow(self).to receive(:system_command).and_return(
          instance_double(SystemCommand::Result, success?: false, exit_status: 56,
                                                status: instance_double(Process::Status, exitstatus: 56)),
        )
        allow(self).to receive(:curl_output).with("-V", use_homebrew_curl: false) do
          allow(Time).to receive(:now).and_return(start_time + elapsed)
          instance_double(SystemCommand::Result, stdout: "curl 7.59.0\nFeatures: HTTP2\n")
        end
      end

      it "passes the remaining timeout to the retry" do
        stub_retry_after(2)
        expect(self).to receive(:system_command).with(
          anything, hash_including(args: array_including("--http1.1"), timeout: 1)
        ).and_return(result)

        curl_with_workarounds(url, timeout: 3)
      end

      it "raises instead of starting the retry after the deadline" do
        stub_retry_after(3)
        expect { curl_with_workarounds(url, timeout: 3) }.to raise_error(Timeout::Error)
      end
    end

    it "shares an explicit deadline between HEAD and its GET fallback" do
      timeouts = []
      allow(self).to receive(:curl_output) do |*_args, **options|
        timeouts << options[:timeout]
        allow(Time).to receive(:now).and_return(start_time + 2)
        result
      end

      curl_headers(url, wanted_headers: ["content-disposition"], deadline: start_time + 3)

      expect(timeouts).to eq([3, 1])
    end

    it "does not start the GET fallback after the deadline" do
      allow(self).to receive(:curl_output) do
        allow(Time).to receive(:now).and_return(start_time + 3)
        result
      end

      expect { curl_headers(url, wanted_headers: ["content-disposition"], deadline: start_time + 3) }
        .to raise_error(Timeout::Error)
    end

    it "subtracts the resume probe from the download timeout" do
      destination = mktmpdir/"download.zip"
      destination.write("partial")
      allow(self).to receive(:curl_headers)
        .with(any_args, hash_including(wanted_headers: ["accept-ranges"], deadline: start_time + 3)) do
          allow(Time).to receive(:now).and_return(start_time + 2)
          { responses: [{ headers: { "accept-ranges" => "bytes" } }] }
        end
      expect(self).to receive(:curl).with(any_args, hash_including(timeout: 1))

      curl_download(url, to: destination, try_partial: true, timeout: 3)
    end
  end

  describe "::http_status_ok?" do
    it "returns `true` when `status` is 1xx or 2xx" do
      expect(http_status_ok?("200")).to be(true)
    end

    it "returns `false` when `status` is not 1xx or 2xx" do
      expect(http_status_ok?("301")).to be(false)
    end

    it "returns `false` when `status` is `nil`" do
      expect(http_status_ok?(nil)).to be(false)
    end
  end

  describe "::strip_progress_bar" do
    it "removes the percentage when other text is glued directly onto it" do
      glued = "############# 100.0%curl: (7) Failed to connect to example.com port 443: Couldn't connect to server"
      expected = "curl: (7) Failed to connect to example.com port 443: Couldn't connect to server"
      expect(strip_progress_bar(glued)).to eq(expected)
    end

    it "reduces a completed progress bar with nothing else on the line to an empty string" do
      expect(strip_progress_bar("############# 100.0%")).to eq("")
    end

    it "leaves plain curl diagnostics without a progress bar unchanged" do
      message = "curl: (6) Could not resolve host: example.com"
      expect(strip_progress_bar(message)).to eq(message)
    end

    it "only strips the line that actually has a progress bar" do
      glued = "Warning: retrying\n### 50.0%curl: (7) timeout"
      expect(strip_progress_bar(glued)).to eq("Warning: retrying\ncurl: (7) timeout")
    end
  end

  describe "::parse_curl_output" do
    let(:body) do
      body = {}

      body[:default] = <<~HTML
        <!DOCTYPE html>
        <html>
          <head>
            <meta charset="utf-8">
            <title>Example</title>
          </head>
          <body>
            <h1>Example</h1>
            <p>Hello, world!</p>
          </body>
        </html>
      HTML

      body[:with_carriage_returns] = body[:default].sub("<html>\n", "<html>\r\n\r\n")

      body[:with_http_status_line] = body[:default].sub("<html>", "HTTP/1.1 200\r\n<html>")

      body
    end

    test_each([:default, :with_carriage_returns, :with_http_status_line]) do |type|
      it "parses a response with a #{type} body" do
        expect(parse_curl_output("#{response_text[:ok]}#{body[type]}"))
          .to eq({ responses: [response_hash[:ok]], body: body[type] })
      end

      it "parses a #{type} body without HTTP response text" do
        expect(parse_curl_output(body[type])).to eq({ responses: [], body: body[type] })
      end
    end

    test_each([
      [:redirection_to_ok, [:redirection, :ok]],
      [:redirections_to_ok, [:redirection2, :redirection1, :redirection, :ok]],
    ]) do |type, responses|
      it "keeps the response order for #{type}" do
        expect(parse_curl_output("#{response_text[type]}#{body[:default]}"))
          .to eq({ responses: responses.map { |key| response_hash[key] }, body: body[:default] })
      end
    end

    it "returns a correct hash when curl output contains HTTP response text and no body" do
      expect(parse_curl_output(response_text[:ok])).to eq({ responses: [response_hash[:ok]], body: "" })
    end

    it "returns correct hash when curl output is blank" do
      expect(parse_curl_output("")).to eq({ responses: [], body: "" })
    end

    it "errors if response count exceeds `max_iterations`" do
      expect do
        parse_curl_output(response_text[:redirections_to_ok], max_iterations: 1)
      end.to raise_error("Too many redirects (max = 1)")
    end
  end

  describe "::parse_curl_response" do
    test_each([:ok, :ok_no_status_text, :ok_blank_header_value, :redirection, :duplicate_header]) do |type|
      it "parses the #{type} response" do
        expect(parse_curl_response(response_text[type])).to eq(response_hash[type])
      end
    end

    it "skips over response header lines with blank header name" do
      expect(parse_curl_response(response_text[:ok_blank_header_name])).to eq(response_hash[:ok])
    end

    it "returns an empty hash when given an empty string" do
      expect(parse_curl_response("")).to eq({})
    end
  end

  describe "::curl_response_last_location" do
    test_each([
      [:redirection, :ok],
      [:redirection2, :redirection1, :redirection, :ok],
    ]) do |types|
      it "returns the last location header from #{types.inspect}" do
        expect(curl_response_last_location(types.map { |type| response_hash[type] }))
          .to eq(response_hash[:redirection][:headers]["location"])
      end
    end

    test_each([:redirection_no_scheme, :redirection_root_relative, :redirection_parent_relative]) do |type|
      it "preserves the location for #{type} by default" do
        expect(curl_response_last_location([response_hash[type], response_hash[:ok]]))
          .to eq(response_hash[type][:headers]["location"])
      end
    end

    test_each([
      [:redirection_no_scheme, "https://brew.sh/test", "https://www.example.com/example/"],
      [:redirection_root_relative, "https://brew.sh/test", "https://brew.sh/example/"],
      [:redirection_parent_relative, "https://brew.sh/test1/test2", "https://brew.sh/test1/example/"],
    ]) do |type, base_url, expected|
      it "returns an absolute URL for #{type} when a base URL is provided" do
        responses = [response_hash[type], response_hash[:ok]]
        expect(curl_response_last_location(responses, absolutize: true, base_url:)).to eq(expected)
      end
    end

    it "skips response hashes without a `:headers` value" do
      expect(curl_response_last_location([
        response_hash[:redirection],
        { status_code: "404", status_text: "Not Found" },
        response_hash[:ok],
      ])).to eq(response_hash[:redirection][:headers]["location"])
    end

    it "returns nil when the response hash doesn't contain a location header" do
      expect(curl_response_last_location([response_hash[:ok]])).to be_nil
    end

    it "uses the last location when the header was sent more than once", :aggregate_failures do
      duplicated = {
        status_code: "301",
        headers:     { "location" => ["https://brew.sh/a", "/b"] },
      }

      expect(curl_response_last_location([duplicated, response_hash[:ok]])).to eq("/b")
      expect(
        curl_response_last_location([duplicated, response_hash[:ok]], absolutize: true,
                                                                      base_url:   "https://brew.sh/test"),
      ).to eq("https://brew.sh/b")
    end
  end

  describe "::curl_response_follow_redirections" do
    it "returns the original URL when there are no location headers" do
      expect(curl_response_follow_redirections([response_hash[:ok]], "https://brew.sh/test1/test2"))
        .to eq("https://brew.sh/test1/test2")
    end

    it "uses the last location when the header was sent more than once" do
      redirect_url = curl_response_follow_redirections(
        [{ status_code: "301", headers: { "location" => ["/a", "/b"] } }, response_hash[:ok]],
        "https://brew.sh/test1/test2",
      )

      expect(redirect_url).to eq("https://brew.sh/b")
    end

    test_each([
      [[:redirection_root_relative], "https://brew.sh/example/"],
      [[:redirection_parent_relative], "https://brew.sh/test1/example/"],
      [[:redirection_parent_relative, :redirection_parent_relative], "https://brew.sh/test1/example/example/"],
    ]) do |redirects, expected|
      it "resolves #{redirects.join(" then ")} relative to the base URL" do
        responses = response_hash.values_at(*redirects, :ok)
        expect(curl_response_follow_redirections(responses, "https://brew.sh/test1/test2")).to eq(expected)
      end
    end

    it "returns new base when there are absolute location(s)", :aggregate_failures do
      url = "https://brew.sh/test1/test2"
      responses = response_hash.values_at(:redirection, :ok)
      expect(curl_response_follow_redirections(responses, url)).to eq(location_urls[0])
      responses = response_hash.values_at(:redirection, :redirection_parent_relative, :ok)
      expect(curl_response_follow_redirections(responses, url)).to eq("#{location_urls[0]}example/")
    end

    context "without a `:headers` value" do
      let(:redirect_url) do
        curl_response_follow_redirections(
          [
            response_hash[:redirection_root_relative],
            { status_code: "404", status_text: "Not Found" },
            response_hash[:ok],
          ],
          "https://brew.sh/test1/test2",
        )
      end

      it "skips response hashes" do
        expect(redirect_url).to eq("https://brew.sh/example/")
      end
    end
  end
end
