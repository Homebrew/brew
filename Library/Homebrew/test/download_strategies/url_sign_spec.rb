# typed: true
# frozen_string_literal: true

require "download_strategy"

RSpec.describe UrlSignDownloadStrategy do
  subject(:strategy) { described_class.new(url, name, version, **specs) }

  let(:name) { "foo" }
  let(:url) { "https://cdn.example.com/foo.tar.gz" }
  let(:version) { "1.2.3" }
  let(:sign_url) { "https://example.com/api/sign" }
  let(:signed_url) { "https://cdn.example.com/foo.tar.gz?sign=abc&t=123" }
  let(:signed_path) { "data.url" }
  let(:body) { { data: { url: signed_url } } }
  let(:specs) do
    {
      using:     :url_sign,
      sign_url:  sign_url,
      json:      { url: "{{url}}" },
      sign_path: signed_path,
    }
  end

  let(:signing_result) { instance_double(SystemCommand::Result, success?: true, stdout: body.to_json, stderr: "") }

  before do
    strategy.temporary_path.dirname.mkpath
    allow(strategy).to receive(:curl_supports_fail_with_body?).and_return(false)
    allow(strategy).to receive_messages(
      resolve_url_basename_time_file_size: [url, "foo.tar.gz", nil, nil, nil, false], curl_output: signing_result,
    )
    allow(strategy).to receive(:curl_download) do
      FileUtils.touch strategy.temporary_path
      nil
    end
  end

  describe "#fetch" do
    it "downloads the URL from the signing response" do
      expect(strategy).to receive(:curl_download)
        .with(signed_url, to: strategy.temporary_path, try_partial: true, timeout: nil)

      strategy.fetch
    end

    it "signs the download URL with a JSON POST" do
      expect(strategy).to receive(:curl_output)
        .with(
          "--fail", "--silent", "--show-error", "--location",
          "--header", "Content-Type: application/json",
          "--data-raw", { url: url }.to_json,
          sign_url,
          timeout:    nil,
          show_error: false
        )
        .and_return(signing_result)

      strategy.fetch
    end

    context "with form data instead of JSON" do
      let(:specs) { { using: :url_sign, sign_url: sign_url, sign_path: signed_path, data: { url: "{{url}}" } } }

      it "signs the download URL with a form POST" do
        expect(strategy).to receive(:curl_output)
          .with(
            "--fail", "--silent", "--show-error", "--location",
            "-d", URI.encode_www_form([[:url, url]]),
            sign_url,
            timeout:    nil,
            show_error: false
          )
          .and_return(signing_result)

        strategy.fetch
      end
    end

    context "with empty form data" do
      let(:specs) { { using: :url_sign, sign_url: sign_url, sign_path: signed_path, data: {} } }

      it "sends a POST" do
        expect(strategy).to receive(:curl_output)
          .with(
            "--fail", "--silent", "--show-error", "--location",
            "--request", "POST",
            sign_url,
            timeout:    nil,
            show_error: false
          )
          .and_return(signing_result)

        strategy.fetch
      end
    end

    context "with `{{url}}` in `sign_url:`" do
      let(:specs) { { using: :url_sign, sign_url: "#{sign_url}?url={{url}}", sign_path: signed_path } }

      it "signs with the URL form-encoded" do
        expect(strategy).to receive(:curl_output)
          .with(
            "--fail", "--silent", "--show-error", "--location",
            "#{sign_url}?url=#{URI.encode_www_form_component(url)}",
            timeout:    nil,
            show_error: false
          )
          .and_return(signing_result)

        strategy.fetch
      end
    end

    context "with declared headers" do
      let(:specs) do
        { using: :url_sign, sign_url: sign_url, sign_path: signed_path, json: { url: "{{url}}" },
          headers: ["x-example: 1"] }
      end

      it "does not follow redirects" do
        expect(strategy).to receive(:curl_output)
          .with(
            "--fail", "--silent", "--show-error", "--location",
            "--max-redirs", "0",
            "--header", "Content-Type: application/json",
            "--data-raw", { url: url }.to_json,
            sign_url,
            timeout:    nil,
            show_error: false
          )
          .and_return(signing_result)

        strategy.fetch
      end
    end

    context "without a request body" do
      let(:specs) { { using: :url_sign, sign_url: sign_url, sign_path: signed_path } }

      it "signs the download URL with a GET" do
        expect(strategy).to receive(:curl_output)
          .with(
            "--fail", "--silent", "--show-error", "--location",
            sign_url,
            timeout:    nil,
            show_error: false
          )
          .and_return(signing_result)

        strategy.fetch
      end
    end

    context "when the signed URL is not at the default path" do
      let(:specs) { { using: :url_sign, sign_url: sign_url } }
      let(:body) { { url: signed_url } }

      it "defaults to the top-level `url`" do
        expect(strategy).to receive(:curl_download)
          .with(signed_url, to: strategy.temporary_path, try_partial: true, timeout: nil)

        strategy.fetch
      end
    end

    context "when the signing response stops before the end of the path" do
      let(:body) { { data: signed_url } }

      it "raises a download error" do
        expect(strategy).not_to receive(:curl_download)

        expect { strategy.fetch }
          .to raise_error(CurlDownloadStrategyError, /unexpected signing response/)
      end
    end

    context "when the signing request fails with a body" do
      let(:signing_result) do
        instance_double(SystemCommand::Result, success?: false, stdout: '{"retcode":4001}', stderr: "curl: (22)")
      end

      it "includes the response body" do
        expect(strategy).not_to receive(:curl_download)

        expect { strategy.fetch }
          .to raise_error(CurlDownloadStrategyError, /signing request failed: curl: \(22\) \(\{"retcode":4001\}\)/)
      end
    end

    context "when the signing request fails" do
      let(:signing_result) do
        instance_double(SystemCommand::Result, success?: false, stdout: "", stderr: "curl: (7) failed")
      end

      it "raises a download error" do
        expect(strategy).not_to receive(:curl_download)

        expect { strategy.fetch }
          .to raise_error(CurlDownloadStrategyError, /signing request failed: curl: \(7\) failed/)
      end
    end

    context "when the signing response is malformed" do
      let(:signing_result) { instance_double(SystemCommand::Result, success?: true, stdout: "<html>", stderr: "") }

      it "raises a download error" do
        expect(strategy).not_to receive(:curl_download)

        expect { strategy.fetch }
          .to raise_error(CurlDownloadStrategyError, /unexpected signing response: <html>/)
      end
    end

    context "when the signer returns a malformed URL" do
      let(:body) { { data: { url: "https://cdn.example.com/bad path" } } }

      it "raises a download error so mirrors are tried" do
        expect(strategy).not_to receive(:curl_download)

        expect { strategy.fetch }
          .to raise_error(CurlDownloadStrategyError, %r{unusable signed URL: https://cdn.example.com/bad path})
      end
    end

    context "when no `sign_url:` is given" do
      let(:specs) { { using: :url_sign } }

      it "raises an argument error" do
        expect(strategy).not_to receive(:curl_output)

        expect { strategy.fetch }.to raise_error(ArgumentError, /needs a `sign_url:`/)
      end
    end
  end

  context "with the real curl arguments" do
    let(:signing_bodies) { [body] }
    let(:signing_args) { [] }
    let(:signing_input) { +"" }
    let(:requests) { [] }
    let(:downloads) { [] }

    before do
      allow(strategy).to receive(:curl_output).and_call_original
      allow(strategy).to receive(:curl_download).and_call_original
      FileUtils.rm_f strategy.temporary_path

      allow(strategy).to receive(:system_command) do |_executable, args:, input: nil, **_options|
        requests << args

        if args.include?("--output")
          downloads << args
          FileUtils.touch strategy.temporary_path
          instance_double(SystemCommand::Result, success?: true, stdout: "", stderr: "", assert_success!: nil)
        else
          signing_args.replace(args)
          signing_input << input.to_s
          stdout = (signing_bodies[downloads.length] || signing_bodies.last).to_json
          instance_double(SystemCommand::Result, success?: true, stdout:, stderr: "", assert_success!: nil)
        end
      end
    end

    context "when the unsigned URL redirects to another origin" do
      let(:specs) { { using: :url_sign, sign_url: sign_url, sign_path: signed_path, headers: ["x-example: 1"] } }

      before do
        allow(strategy).to receive(:resolve_url_basename_time_file_size)
          .and_return(["https://cdn.example.net/foo.tar.gz", "foo.tar.gz", nil, nil, nil, true])
      end

      it "keeps the signing headers" do
        strategy.fetch

        expect(signing_args).to include("--header", "x-example: 1")
      end
    end

    context "when the unsigned URL redirects within the same origin" do
      let(:specs) do
        { using: :url_sign, sign_url: sign_url, sign_path: signed_path, headers: ["Authorization: Bearer x"] }
      end

      before do
        allow(strategy).to receive(:resolve_url_basename_time_file_size)
          .and_return(["https://cdn.example.com/other.tar.gz", "other.tar.gz", nil, nil, nil, true])
      end

      it "keeps the authorization header for signing" do
        strategy.fetch

        expect((signing_args + [signing_input]).join).to include("Authorization: Bearer x")
      end
    end

    context "when both `header:` and `headers:` are given" do
      let(:specs) do
        { using: :url_sign, sign_url: sign_url, sign_path: signed_path, header: "x-one: 1", headers: ["x-two: 2"] }
      end

      it "signs with each header once" do
        strategy.fetch

        expect(signing_args.count("x-one: 1")).to eq(1)
      end
    end

    context "when the download is not the signing request" do
      let(:specs) { { using: :url_sign, sign_url: sign_url, sign_path: signed_path, headers: ["x-example: 1"] } }

      before do
        # Let the probe of the unsigned URL run, so its request is captured too.
        allow(strategy).to receive(:resolve_url_basename_time_file_size).and_call_original
      end

      it "only sends the declared headers to the signing request" do
        strategy.fetch

        others = requests.reject { |args| args.include?(sign_url) }
        expect(others.flatten).not_to include("x-example: 1")
      end
    end

    context "when a metadata-only probe runs" do
      let(:specs) { { using: :url_sign, sign_url: sign_url, sign_path: signed_path, headers: ["x-example: 1"] } }

      before do
        allow(strategy).to receive(:resolve_url_basename_time_file_size).and_call_original
        allow(strategy).to receive(:system_command) do |_executable, args:, **_options|
          requests << args
          instance_double(SystemCommand::Result, success?: true, stdout: "", stderr: "", assert_success!: nil,
                                                exit_status: instance_double(Process::Status, exitstatus: 0))
        end
      end

      it "does not send the declared headers" do
        begin
          strategy.resolved_time_file_size
        rescue RuntimeError
          # The stubbed probe has no usable headers.
        end

        expect(requests.flatten).not_to include("x-example: 1")
      end
    end

    context "when a retry signs again" do
      let(:specs) { { using: :url_sign, sign_url: sign_url, sign_path: signed_path, headers: ["x-example: 1"] } }
      let(:signing_bodies) do
        [{ data: { url: "https://cdn.example.net/foo.tar.gz?sign=1" } }, { data: { url: signed_url } }]
      end

      it "still sends the signing headers" do
        strategy.fetch
        FileUtils.rm_f strategy.cached_location
        strategy.fetch

        expect(signing_args).to include("--header", "x-example: 1")
      end
    end

    context "when no `sign_url:` is given" do
      let(:specs) { { using: :url_sign } }

      it "raises an argument error" do
        expect(strategy).not_to receive(:curl_output)

        expect { strategy.fetch }.to raise_error(ArgumentError, /needs a `sign_url:`/)
      end
    end
  end
end
