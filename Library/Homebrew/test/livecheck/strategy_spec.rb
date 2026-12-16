# typed: true
# frozen_string_literal: true

require "livecheck/strategy"

RSpec.describe Homebrew::Livecheck::Strategy do
  subject(:strategy) { described_class }

  def url = "https://brew.sh/"

  def post_hash
    {
      empty:   "",
      boolean: "true",
      number:  "1",
      string:  "a + b = c",
    }
  end
  let(:response_hash) do
    response_hash = {}

    response_hash[:ok] = {
      status_code: "200",
      status_text: "OK",
      headers:     {
        "cache-control"  => [
          "max-age=604800, must-revalidate",
          "public, no-transform",
        ],
        "content-type"   => "text/html; charset=UTF-8",
        "date"           => "Wed, 1 Jan 2020 01:23:45 GMT",
        "expires"        => "Wed, 31 Jan 2020 01:23:45 GMT",
        "last-modified"  => "Thu, 1 Jan 2019 01:23:45 GMT",
        "content-length" => "123",
      },
    }

    response_hash[:redirection] = {
      status_code: "301",
      status_text: "Moved Permanently",
      headers:     {
        "cache-control"  => [
          "max-age=604800, must-revalidate",
          "public, no-transform",
        ],
        "content-type"   => "text/html; charset=UTF-8",
        "date"           => "Wed, 1 Jan 2020 01:23:45 GMT",
        "expires"        => "Wed, 31 Jan 2020 01:23:45 GMT",
        "last-modified"  => "Thu, 1 Jan 2019 01:23:45 GMT",
        "content-length" => "123",
        "location"       => "https://brew.sh/redirection",
      },
    }

    response_hash
  end
  let(:body) do
    <<~HTML
      <!DOCTYPE html>
      <html>
        <head>
          <meta charset="utf-8">
          <title>Thank you!</title>
        </head>
        <body>
          <h1>Download</h1>
          <p>This download link could have been made publicly available in a reasonable fashion but we appreciate that you jumped through the hoops that we carefully set up!: <a href="https://brew.sh/example-1.2.3.tar.gz">Example v1.2.3</a></p>
          <p>The current legacy version is: <a href="https://brew.sh/example-0.1.2.tar.gz">Example v0.1.2</a></p>
        </body>
      </html>
    HTML
  end

  describe "::from_symbol" do
    it "returns the Strategy module represented by the Symbol argument" do
      expect(strategy.from_symbol(:page_match)).to eq(Homebrew::Livecheck::Strategy::PageMatch)
    end

    it "returns `nil` if the argument is `nil`" do
      expect(strategy.from_symbol(nil)).to be_nil
    end
  end

  describe "::from_url" do
    let(:sourceforge_url) { "https://sourceforge.net/projects/test" }

    context "when a regex or `strategy` block is not provided" do
      it "returns an array of usable strategies which doesn't include PageMatch" do
        expect(strategy.from_url(sourceforge_url)).to eq([Homebrew::Livecheck::Strategy::Sourceforge])
      end
    end

    context "when a regex or `strategy` block is provided" do
      it "returns an array of usable strategies including PageMatch, sorted in descending order by priority" do
        expect(strategy.from_url(sourceforge_url, regex_provided: true))
          .to eq(
            [Homebrew::Livecheck::Strategy::Sourceforge, Homebrew::Livecheck::Strategy::PageMatch],
          )
      end
    end

    context "when a `strategy` block is required and one is provided" do
      it "prefers JSON to page matching" do
        # The strategies array is naturally in alphabetic order when all
        # applicable strategies have the same priority
        expect(strategy.from_url(url, livecheck_strategy: :json, block_provided: true))
          .to eq([Homebrew::Livecheck::Strategy::Json, Homebrew::Livecheck::Strategy::PageMatch])
      end

      it "prefers page matching to XML" do
        expect(strategy.from_url(url, livecheck_strategy: :xml, block_provided: true))
          .to eq([Homebrew::Livecheck::Strategy::PageMatch, Homebrew::Livecheck::Strategy::Xml])
      end

      it "prefers page matching to YAML" do
        expect(strategy.from_url(url, livecheck_strategy: :yaml, block_provided: true))
          .to eq([Homebrew::Livecheck::Strategy::PageMatch, Homebrew::Livecheck::Strategy::Yaml])
      end
    end

    context "when a `strategy` block is required and one is not provided" do
      it "returns an array of usable strategies not including the specified strategy" do
        expect([
          strategy.from_url(url, livecheck_strategy: :json, block_provided: false),
          strategy.from_url(url, livecheck_strategy: :xml, block_provided: false),
          strategy.from_url(url, livecheck_strategy: :yaml, block_provided: false),
        ]).to all(eq([]))
      end
    end
  end

  describe "::post_args" do
    def json_string = '{"empty":"","boolean":"true","number":"1","string":"a + b = c"}'

    def form_string = "empty=&boolean=true&number=1&string=a+%2B+b+%3D+c"

    let(:form_string_content_length) { "Content-Length: #{form_string.length}" }
    let(:json_string_content_length) { "Content-Length: #{json_string.length}" }

    it "returns an array including `--data` and an encoded form data string", :aggregate_failures do
      expect(strategy.post_args(post_form: post_hash))
        .to eq(["--data", form_string, "--header", form_string_content_length])

      # If both `post_form` and `post_json` are present, only `post_form` will
      # be used.
      expect(strategy.post_args(post_form: post_hash, post_json: post_hash))
        .to eq(["--data", form_string, "--header", form_string_content_length])
    end

    it "returns an array including `--json` and a JSON string" do
      expect(strategy.post_args(post_json: post_hash))
        .to eq(["--json", json_string, "--header", json_string_content_length])
    end

    it "returns an empty array if `post_form` value is blank" do
      expect(strategy.post_args(post_form: {})).to eq([])
    end

    it "returns an empty array if `post_json` value is blank" do
      expect(strategy.post_args(post_json: {})).to eq([])
    end

    it "returns an empty array if hash argument doesn't have a `post_form` or `post_json` value" do
      expect(strategy.post_args).to eq([])
    end
  end

  describe "::page_headers" do
    let(:responses) { [response_hash[:ok]] }

    it "returns headers from fetched content" do
      allow(strategy).to receive(:curl_headers).and_return({ responses:, body: })

      expect(strategy.page_headers(url)).to eq([responses.first[:headers]])
    end

    context "with a slow HEAD request and GET fallback" do
      before do
        start_time = Time.at(1_700_000_000)
        allow(Time).to receive(:now).and_return(start_time)
        allow(strategy).to receive(:curl_version).and_return(Version.new("8.10"))
        allow(strategy).to receive(:curl_output) do |*args, **options|
          raise Timeout::Error if options.fetch(:timeout) < 12

          allow(Time).to receive(:now).and_return(Time.now + 12)
          headers = "HTTP/1.1 200 OK\r\n"
          headers += "Content-Disposition: attachment; filename=example-1.2.3.zip\r\n" if args.include?("GET")
          instance_double(SystemCommand::Result, success?: true, stdout: "#{headers}\r\n")
        end
      end

      it "allows each request its own timeout" do
        expect(strategy.page_headers(url)).to eq([
          { "content-disposition" => "attachment; filename=example-1.2.3.zip" },
        ])
      end
    end

    context "with a redirect" do
      let(:headers_request) do
        receive(:curl_headers).with(
          "--max-redirs",
          "5",
          "--proto-redir",
          "=https",
          url,
          wanted_headers:    ["location", "content-disposition"],
          use_homebrew_curl: false,
          cookies:           nil,
          header:            nil,
          referer:           nil,
          user_agent:        :default,
          **Homebrew::Livecheck::Strategy::DEFAULT_CURL_OPTIONS,
        ).and_return({ responses:, body: })
      end

      it "only allows HTTPS redirects", :aggregate_failures do
        expect(strategy).to headers_request

        expect(strategy.page_headers(url)).to eq([responses.first[:headers]])
      end
    end

    context "with cookies in the URL options" do
      let(:versions) do
        allow(strategy).to receive(:curl_headers).and_return({ responses:, body: })

        strategy.page_headers(
          url,
          options: Homebrew::Livecheck::Options.new(cookies: { "cookie_key" => "cookie_value" }),
        )
      end

      it "handles the cookies" do
        expect(versions).to eq([responses.first[:headers]])
      end
    end

    context "with custom URL headers" do
      before { allow(strategy).to receive(:curl_headers).and_return({ responses:, body: }) }

      let(:options) { Homebrew::Livecheck::Options.new(header: ["Accept: */*", "X-Requested-With: XMLHttpRequest"]) }

      it "handles `header` `url` options", :aggregate_failures do
        expect(strategy.page_headers(url, options: Homebrew::Livecheck::Options.new(header: "Accept: */*")))
          .to eq([responses.first[:headers]])
        expect(strategy.page_headers(url, options:)).to eq([responses.first[:headers]])
      end
    end

    it "handles `post_form` `url` options" do
      allow(strategy).to receive(:curl_headers).and_return({ responses:, body: })

      expect(strategy.page_headers(url, options: Homebrew::Livecheck::Options.new(post_form: post_hash)))
        .to eq([responses.first[:headers]])
    end

    it "handles `post_json` `url` options" do
      allow(strategy).to receive(:curl_headers).and_return({ responses:, body: })

      expect(strategy.page_headers(url, options: Homebrew::Livecheck::Options.new(post_json: post_hash)))
        .to eq([responses.first[:headers]])
    end

    it "handles `referer` `url` option" do
      allow(strategy).to receive(:curl_headers).and_return({ responses:, body: })

      expect(strategy.page_headers(url, options: Homebrew::Livecheck::Options.new(referer: "https://brew.sh/")))
        .to eq([responses.first[:headers]])
    end

    it "handles `user_agent` `url` option" do
      allow(strategy).to receive(:curl_headers).and_return({ responses:, body: })

      expect(strategy.page_headers(url, options: Homebrew::Livecheck::Options.new(user_agent: :browser)))
        .to eq([responses.first[:headers]])
    end

    it "returns an empty array if `curl_headers` only raises an `ErrorDuringExecution` error", :aggregate_failures do
      allow(strategy).to receive(:curl_headers).and_raise(ErrorDuringExecution.new([], status: 1))

      # TODO: Remove this line when removing the user agent fallback logic
      expect(Utils::Output).not_to receive(:odeprecated)

      expect(strategy.page_headers(url)).to eq([])
    end

    it "returns an empty array if `curl_headers` returns a hash without responses", :aggregate_failures do
      allow(strategy).to receive(:curl_headers).and_return({})

      # TODO: Remove this line when removing the user agent fallback logic
      expect(Utils::Output).not_to receive(:odeprecated)

      expect(strategy.page_headers(url)).to eq([])
    end

    # TODO: Remove this block when removing the user agent fallback logic
    context "when the `:default` user agent request fails" do
      before do
        allow(strategy).to receive(:curl_headers) do |*_args, user_agent:, **|
          raise ErrorDuringExecution.new([], status: 1) if user_agent == :default

          { responses:, body: }
        end
      end

      it "deprecates the user agent fallback if the `:browser` user agent request succeeds" do
        expect(Utils::Output).to receive(:odeprecated).with(
          "the user agent fallback in `page_headers`",
          "the `user_agent:` option in a `livecheck` block",
        )

        strategy.page_headers(url)
      end

      it "returns headers from the `:browser` user agent request" do
        allow(Utils::Output).to receive(:odeprecated)

        expect(strategy.page_headers(url)).to eq([responses.first[:headers]])
      end
    end

    # TODO: Remove this block when removing the user agent fallback logic
    context "if `:default` doesn't return headers but `:browser` succeeds" do
      before do
        allow(strategy).to receive(:curl_headers) do |*_args, user_agent:, **|
          next { responses: [], body: } if user_agent == :default

          { responses:, body: }
        end
      end

      it "deprecates the user agent fallback" do
        expect(Utils::Output).to receive(:odeprecated)
          .with("the user agent fallback in `page_headers`", "the `user_agent:` option in a `livecheck` block")

        strategy.page_headers(url)
      end
    end
  end

  describe "::page_content" do
    subject(:success_status) { instance_double(Process::Status, success?: true, exitstatus: 0) }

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
        #{body.rstrip}
      EOS

      redirect = response_hash[:redirection]
      response_text[:redirection_to_ok] = response_text[:ok].sub(
        "HTTP/1.1 #{response_hash.dig(:ok, :status_code)} #{response_hash.dig(:ok, :status_text)}\r",
        "HTTP/1.1 #{redirect[:status_code]} #{redirect[:status_text]}\r\n" \
        "Location: #{redirect.dig(:headers, "location")}\r",
      )

      response_text
    end

    let(:failure_status) { instance_double(Process::Status, success?: false, exitstatus: 1) }

    def curl_version = Version.new("8.7.1")

    it "returns hash including fetched content" do
      allow_any_instance_of(Utils::Curl).to receive(:curl_version).and_return(curl_version)
      allow(strategy).to receive(:curl_output).and_return([response_text[:ok], nil, success_status])

      expect(strategy.page_content(url)).to eq({ content: body })
    end

    context "with HTTPS redirect support" do
      before do
        allow_any_instance_of(Utils::Curl).to receive(:curl_version).and_return(curl_version)
      end

      let(:curl_request) do
        receive(:curl_output).with(
          "--no-fail",
          "--fail-with-body",
          "--include",
          "--location",
          "--max-redirs",
          "5",
          "--proto-redir",
          "=https",
          "--silent",
          "--compressed",
          url,
          **Homebrew::Livecheck::Strategy::DEFAULT_CURL_OPTIONS,
          use_homebrew_curl: false,
          cookies:           nil,
          header:            nil,
          referer:           nil,
          user_agent:        :default,
        ).and_return([response_text[:ok], nil, success_status])
      end

      it "only allows HTTPS redirects", :aggregate_failures do
        expect(strategy).to curl_request

        expect(strategy.page_content(url)).to eq({ content: body })
      end
    end

    context "with curl compression support" do
      before do
        allow_any_instance_of(Utils::Curl).to receive(:curl_version).and_return(curl_version)
        allow_any_instance_of(Utils::Curl).to receive(:curl_output).and_return(
          [response_text[:ok], nil, success_status],
        )
      end

      let(:curl_request) do
        receive(:curl_output).with(
          "--no-fail",
          "--fail-with-body",
          *Homebrew::Livecheck::Strategy::PAGE_CONTENT_CURL_ARGS,
          url,
          **Homebrew::Livecheck::Strategy::DEFAULT_CURL_OPTIONS,
          use_homebrew_curl: false,
          cookies:           nil,
          header:            nil,
          referer:           nil,
          user_agent:        :default,
        )
      end

      it "handles `compressed` `url` option", :aggregate_failures do
        expect_any_instance_of(Utils::Curl).to curl_request
        expect(strategy.page_content(url, options: Homebrew::Livecheck::Options.new(compressed: false)))
          .to eq({ content: body })
      end
    end

    context "with cookies in the URL options" do
      let(:versions) do
        allow_any_instance_of(Utils::Curl).to receive(:curl_version).and_return(curl_version)
        allow(strategy).to receive(:curl_output).and_return([response_text[:ok], nil, success_status])

        strategy.page_content(
          url,
          options: Homebrew::Livecheck::Options.new(cookies: { "cookie_key" => "cookie_value" }),
        )
      end

      it "handles the cookies" do
        expect(versions).to eq({ content: body })
      end
    end

    context "with custom URL headers" do
      before do
        allow_any_instance_of(Utils::Curl).to receive(:curl_version).and_return(curl_version)
        allow(strategy).to receive(:curl_output).and_return([response_text[:ok], nil, success_status])
      end

      let(:options) { Homebrew::Livecheck::Options.new(header: ["Accept: */*", "X-Requested-With: XMLHttpRequest"]) }

      it "handles `header` `url` option", :aggregate_failures do
        expect(strategy.page_content(url, options: Homebrew::Livecheck::Options.new(header: "Accept: */*")))
          .to eq({ content: body })
        expect(strategy.page_content(url, options:)).to eq({ content: body })
      end
    end

    it "handles `post_form` `url` option" do
      allow_any_instance_of(Utils::Curl).to receive(:curl_version).and_return(curl_version)
      allow(strategy).to receive(:curl_output).and_return([response_text[:ok], nil, success_status])

      expect(strategy.page_content(url, options: Homebrew::Livecheck::Options.new(post_form: post_hash)))
        .to eq({ content: body })
    end

    it "handles `post_json` `url` option" do
      allow_any_instance_of(Utils::Curl).to receive(:curl_version).and_return(curl_version)
      allow(strategy).to receive(:curl_output).and_return([response_text[:ok], nil, success_status])

      expect(strategy.page_content(url, options: Homebrew::Livecheck::Options.new(post_json: post_hash)))
        .to eq({ content: body })
    end

    it "handles `referer` `url` option" do
      allow_any_instance_of(Utils::Curl).to receive(:curl_version).and_return(curl_version)
      allow(strategy).to receive(:curl_output).and_return([response_text[:ok], nil, success_status])

      expect(strategy.page_content(url, options: Homebrew::Livecheck::Options.new(referer: "https://brew.sh/")))
        .to eq({ content: body })
    end

    it "handles `user_agent` `url` option" do
      allow_any_instance_of(Utils::Curl).to receive(:curl_version).and_return(curl_version)
      allow(strategy).to receive(:curl_output).and_return([response_text[:ok], nil, success_status])

      expect(strategy.page_content(url, options: Homebrew::Livecheck::Options.new(user_agent: :browser)))
        .to eq({ content: body })
    end

    it "returns error `messages` from `stderr` in the return hash on failure when `stderr` is not `nil`" do
      error_message = "curl: (6) Could not resolve host: brew.sh"
      allow_any_instance_of(Utils::Curl).to receive(:curl_version).and_return(curl_version)
      allow(strategy).to receive(:curl_output).and_return([
        nil,
        error_message,
        instance_double(Process::Status, success?: false, exitstatus: 6),
      ])

      expect(strategy.page_content(url)).to eq({ messages: [error_message] })
    end

    it "returns default error `messages` in the return hash on failure when `stderr` is `nil`", :aggregate_failures do
      allow_any_instance_of(Utils::Curl).to receive(:curl_version).and_return(curl_version)
      allow(strategy).to receive(:curl_output).and_return([nil, nil, failure_status])

      # TODO: Remove this line when removing the user agent fallback logic
      expect(Utils::Output).not_to receive(:odeprecated)

      expect(strategy.page_content(url)).to eq({ messages: ["cURL failed without a detectable error"] })
    end

    it "returns hash including `final_url` if it differs from initial `url`" do
      allow_any_instance_of(Utils::Curl).to receive(:curl_version).and_return(curl_version)
      allow(strategy).to receive(:curl_output).and_return([response_text[:redirection_to_ok], nil, success_status])

      expect(strategy.page_content(url)).to eq({ content: body, final_url: "https://brew.sh/redirection" })
    end

    # TODO: Remove this block when removing the user agent fallback logic
    context "when the `:default` user agent request fails" do
      before do
        allow_any_instance_of(Utils::Curl).to receive(:curl_version).and_return(curl_version)
        allow(strategy).to receive(:curl_output) do |*_args, user_agent:, **|
          next [nil, nil, failure_status] if user_agent == :default

          [response_text[:ok], nil, success_status]
        end
      end

      it "deprecates the user agent fallback if the `:browser` user agent request succeeds" do
        expect(Utils::Output).to receive(:odeprecated).with(
          "the user agent fallback in `page_content`",
          "the `user_agent:` option in a `livecheck` block",
        )

        strategy.page_content(url)
      end

      it "returns hash including content from the `:browser` user agent request" do
        allow(Utils::Output).to receive(:odeprecated)

        expect(strategy.page_content(url)).to eq({ content: body })
      end
    end
  end

  describe "::handle_block_return" do
    it "returns an array of version strings when given a valid value", :aggregate_failures do
      expect(strategy.handle_block_return("1.2.3")).to eq(["1.2.3"])
      expect(strategy.handle_block_return(["1.2.3", "1.2.4"])).to eq(["1.2.3", "1.2.4"])
      expect(strategy.handle_block_return([Version.new("1.2.3"), "1.2.4"])).to eq(["1.2.3", "1.2.4"])
      expect(strategy.handle_block_return([Version.new("1.2.3"), nil, "1.2.4"])).to eq(["1.2.3", "1.2.4"])
      expect(strategy.handle_block_return([Version.new("1.2.3"), "1.2.3", nil, "1.2.4"])).to eq(["1.2.3", "1.2.4"])
    end

    it "returns an empty array when given a nil value" do
      expect(strategy.handle_block_return(nil)).to eq([])
    end

    it "errors when given an invalid value" do
      expect { strategy.handle_block_return(123) }
        .to raise_error(TypeError, Homebrew::Livecheck::Strategy::INVALID_BLOCK_RETURN_VALUE_MSG)
    end
  end
end
