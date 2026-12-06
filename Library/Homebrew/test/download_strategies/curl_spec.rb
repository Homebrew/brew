# typed: true
# frozen_string_literal: true

require "download_strategy"

RSpec.describe CurlDownloadStrategy do
  subject(:strategy) { described_class.new(url, name, version, **specs) }

  let(:name) { "foo" }
  let(:url) { "https://example.com/foo.tar.gz" }
  let(:version) { "1.2.3" }
  let(:specs) { { user: "download:123456" } }
  let(:artifact_domain) { nil }
  let(:headers) do
    {
      "accept-ranges"  => "bytes",
      "content-length" => "37182",
    }
  end

  let(:responses) { [{ headers: }] }

  before do
    allow(strategy).to receive(:curl_headers).with(any_args)
                                             .and_return({ responses: })
  end

  describe "optional aria2 transfers" do
    let(:specs) { {} }
    let(:checksum) { Checksum.new("a" * 64) }
    let(:headers) { super().merge("content-length" => (64 * 1024 * 1024).to_s) }
    let(:responses) { [{ status_code: "200", headers: }] }

    before do
      strategy.aria2_checksum = checksum
      allow(strategy).to receive_messages(cached_location: mktmpdir/"file", symlink_location: mktmpdir/"link")
    end

    it "publishes a successful aria2 download through the standard cache path" do
      allow(Utils::Aria2).to receive(:download?) do |_, _, to:, **|
        to.write("archive")
        true
      end

      strategy.fetch

      expect(strategy.symlink_location.read).to eq("archive")
    end

    it "falls back to curl when aria2 fails" do
      allow(Utils::Aria2).to receive(:download?).and_return(false)
      expect(strategy).to receive(:_curl_download).with(url, strategy.temporary_path, nil) do |_, to, _|
        to.write("archive")
        nil
      end

      strategy.fetch
    end

    context "when the server does not advertise byte ranges" do
      let(:headers) { super().except("accept-ranges") }

      it "uses curl directly" do
        allow(strategy).to receive(:_curl_download) {
          strategy.temporary_path.write("archive")
          nil
        }
        expect(Utils::Aria2).not_to receive(:download?)

        strategy.fetch
      end
    end

    context "with a caller-supplied header" do
      let(:specs) { { headers: ["Authorization: test"] } }

      it "uses curl directly" do
        allow(strategy).to receive(:_curl_download) {
          strategy.temporary_path.write("archive")
          nil
        }
        expect(Utils::Aria2).not_to receive(:download?)

        strategy.fetch
      end
    end
  end

  it "parses the opts and sets the corresponding args" do
    expect(strategy._curl_args).to eq(["--user", "download:123456"])
  end

  context "with header and headers set" do
    let(:specs) { { header: "foo", headers: ["bar"] } }

    it "sends both" do
      expect(strategy._curl_args).to eq(["--header", "bar", "--header", "foo"])
    end
  end

  test_each([
    "https://other.example.org/foo.tar.gz",
    "https://example.com:8443/foo.tar.gz",
    "http://example.com/foo.tar.gz",
  ]) do |request_url|
    it "does not send source credentials to #{request_url}" do
      expect(strategy._curl_args(request_url)).not_to include("--user", "download:123456")
    end
  end

  it "retains source credentials for same-origin requests after inspecting another origin" do
    strategy._curl_args("https://other.example.org/foo.tar.gz")

    expect(strategy._curl_args("https://EXAMPLE.com:443/redirected.tar.gz"))
      .to include("--user", "download:123456")
  end

  context "with an authorization header and no cached curl version" do
    subject(:strategy) do
      Class.new(described_class) do
        T.bind(self, T.class_of(CurlDownloadStrategy))
        public :curl_output
      end.new(url, name, version, **specs)
    end

    let(:specs) { { headers: ["Authorization: token test-token"] } }

    it "probes the version without download headers before passing them through standard input" do
      ENV.delete("HOMEBREW_CURL_VERSION")
      allow(strategy).to receive(:curl_path).and_return("/usr/bin/curl")
      allow(strategy).to receive(:system_command)
        .with(/curl/, hash_including(args: array_including("-V"), input: ""))
        .and_return(instance_double(SystemCommand::Result, success?: true, stdout: "curl 8.7.1"))

      expect(strategy).to receive(:system_command)
        .with(/curl/, hash_including(args:  array_including(url, "--header", "@-"),
                                     input: "Authorization: token test-token\n"))
        .and_return(instance_double(SystemCommand::Result, success?: true))

      strategy.curl_output(url)
    end
  end

  context "with a deferred HOMEBREW_ secret in a header" do
    let(:specs) { { headers: [header] } }
    let(:header) do
      ENV["HOMEBREW_PRIVATE_TOKEN"] = "glpat-secret"
      ENV.clear_sensitive_environment_for_eval! { "PRIVATE-TOKEN: #{ENV.fetch("HOMEBREW_PRIVATE_TOKEN", nil)}" }
    end

    after { ENV.delete("HOMEBREW_PRIVATE_TOKEN") }

    it "does not expand the placeholder outside Downloadable#fetch" do
      expect(header).to include(EnvSensitive::DEFERRED_PLACEHOLDER_PREFIX)
      expect(strategy._curl_args).to include(header)
      expect(strategy._curl_args).to include("--max-redirs", "0")
    end
  end

  context "with a deferred HOMEBREW_ secret in the URL" do
    let(:url) do
      ENV["HOMEBREW_PRIVATE_TOKEN"] = "glpat-secret"
      ENV.clear_sensitive_environment_for_eval! do
        "https://example.com/foo.tar.gz?private_token=#{ENV.fetch("HOMEBREW_PRIVATE_TOKEN", nil)}"
      end
    end

    after { ENV.delete("HOMEBREW_PRIVATE_TOKEN") }

    it "does not expand the placeholder outside Downloadable#fetch" do
      expect(url).to include(EnvSensitive::DEFERRED_PLACEHOLDER_PREFIX)
      expect(strategy).to receive(:system_command)
        .with(
          /curl/,
          hash_including(args: array_including(url)),
        )
        .at_least(:once)
        .and_return(instance_double(SystemCommand::Result, success?: true, stdout: "", assert_success!: nil))

      strategy.temporary_path.dirname.mkpath
      FileUtils.touch strategy.temporary_path
      strategy.fetch
    end
  end

  describe "#fetch with a timeout and no cached download" do
    let(:start_time) { Time.at(1_700_000_000) }

    before do
      allow(Time).to receive(:now).and_return(start_time)
      allow(strategy).to receive(:curl_headers).and_raise(Timeout::Error)
    end

    it "bounds the request used to resolve the cache filename" do
      expect(strategy).to receive(:curl_headers)
        .with(url, wanted_headers: ["content-disposition"], deadline: start_time + 1)
        .and_raise(Timeout::Error)

      expect { strategy.fetch(timeout: 1) }.to raise_error(Timeout::Error)
    end

    it "reports an expired download deadline in a fresh process" do
      output = Utils.popen_read(
        *HOMEBREW_RUBY_EXEC_ARGS, "-I", $LOAD_PATH.join(File::PATH_SEPARATOR),
        "-rglobal", "-rdownload_strategy", "-e", <<~RUBY, err: :out
          begin
            CurlDownloadStrategy.new("#{url}", "#{name}", "#{version}").fetch(timeout: 0)
          rescue Timeout::Error => e
            puts e.message
          end
        RUBY
      )

      expect(output).to eq("Timed out downloading #{url}: Timeout::Error\n")
    end

    it "clears the deadline after a failed fetch" do
      begin
        strategy.fetch(timeout: 1)
      rescue Timeout::Error
        nil
      end

      expect(strategy).to receive(:curl_headers)
        .with(url, wanted_headers: ["content-disposition"], deadline: nil)
        .and_return({ responses: })

      strategy.basename
    end
  end

  def prepare_partial_download
    allow(Homebrew::EnvConfig).to receive(:artifact_domain).and_return(artifact_domain)

    strategy.temporary_path.dirname.mkpath
    FileUtils.touch strategy.temporary_path
  end

  def stub_cross_host_redirect
    allow(strategy).to receive(:resolve_url_basename_time_file_size)
      .and_return(["https://other.example.org/foo.tar.gz", "foo.tar.gz", nil, 0, nil, true])
  end

  describe "#fetch" do
    before { prepare_partial_download }

    context "when the destination cannot be written" do
      let(:specs) { { mirrors: ["https://mirror.example.com/foo.tar.gz"] } }

      it "does not try a mirror after a local write failure" do
        expect(strategy).to receive(:curl).once
                                          .and_raise(ErrorDuringExecution.new(["curl", url], status: 23))

        expect { strategy.fetch }.to raise_error(DownloadWriteError)
      end
    end

    it "calls curl with default arguments" do
      expect(strategy).to receive(:curl).with(
        "--remote-time",
        "--output", an_instance_of(String),
        # example.com supports partial requests.
        "--continue-at", "-",
        "--location",
        url,
        an_instance_of(Hash)
      )

      strategy.fetch
    end

    context "with an explicit user agent" do
      let(:specs) { { user_agent: "Mozilla/25.0.1" } }

      it "adds the appropriate curl args" do
        expect(strategy).to receive(:system_command)
          .with(
            /curl/,
            hash_including(args: array_including_cons("--user-agent", "Mozilla/25.0.1")),
          )
          .at_least(:once)
          .and_return(instance_double(SystemCommand::Result, success?: true, stdout: "", assert_success!: nil))

        strategy.fetch
      end
    end

    context "with a generalized fake user agent" do
      alias_matcher :a_string_matching, :match

      let(:specs) { { user_agent: :fake } }

      it "adds the appropriate curl args" do
        expect(strategy).to receive(:system_command)
          .with(
            /curl/,
            hash_including(args: array_including_cons(
              "--user-agent",
              a_string_matching(/Mozilla.*Mac OS X 10_15_7.*AppleWebKit/),
            )),
          )
          .at_least(:once)
          .and_return(instance_double(SystemCommand::Result, success?: true, stdout: "", assert_success!: nil))

        strategy.fetch
      end
    end

    context "with cookies set" do
      let(:specs) do
        {
          cookies: {
            coo: "k/e",
            mon: "ster",
          },
        }
      end

      it "adds the appropriate curl args and does not URL-encode the cookies" do
        expect(strategy).to receive(:system_command)
          .with(
            /curl/,
            hash_including(args: array_including_cons("-b", "coo=k/e;mon=ster")),
          )
          .at_least(:once)
          .and_return(instance_double(SystemCommand::Result, success?: true, stdout: "", assert_success!: nil))

        strategy.fetch
      end
    end

    context "with referer set" do
      let(:specs) { { referer: "https://somehost/also" } }

      it "adds the appropriate curl args" do
        expect(strategy).to receive(:system_command)
          .with(
            /curl/,
            hash_including(args: array_including_cons("-e", "https://somehost/also")),
          )
          .at_least(:once)
          .and_return(instance_double(SystemCommand::Result, success?: true, stdout: "", assert_success!: nil))

        strategy.fetch
      end
    end

    context "with headers set" do
      alias_matcher :a_string_matching, :match

      let(:specs) { { headers: ["foo", "bar"] } }

      it "adds the appropriate curl args" do
        expect(strategy).to receive(:system_command)
          .with(
            /curl/,
            hash_including(
              args: array_including_cons("--header", "foo").and(array_including_cons("--header", "bar")),
            ),
          )
          .at_least(:once)
          .and_return(instance_double(SystemCommand::Result, success?: true, stdout: "", assert_success!: nil))

        strategy.fetch
      end
    end

    context "with a deferred HOMEBREW_ secret in a header" do
      let(:specs) { { headers: [header] } }
      let(:header) do
        ENV["HOMEBREW_PRIVATE_TOKEN"] = "glpat-secret"
        ENV.clear_sensitive_environment_for_eval! { "PRIVATE-TOKEN: #{ENV.fetch("HOMEBREW_PRIVATE_TOKEN", nil)}" }
      end

      before do
        strategy.allow_deferred_environment_expansion!
      end

      after { ENV.delete("HOMEBREW_PRIVATE_TOKEN") }

      it "keeps location handling but refuses redirects while sending caller-supplied headers" do
        expect(strategy).to receive(:system_command) do |_command, options|
          if options[:args].include?("PRIVATE-TOKEN: glpat-secret")
            expect(options[:args]).to include("--location", "--max-redirs", "0")
          end

          instance_double(SystemCommand::Result, success?: true, stdout: "", assert_success!: nil)
        end.at_least(:once)

        strategy.fetch
      end
    end

    context "when a redirect crosses to another host" do
      let(:specs) { { headers: ["PRIVATE-TOKEN: glpat-secret"] } }

      before { stub_cross_host_redirect }

      it "does not forward caller-supplied headers to the new host" do
        expect(strategy).to receive(:system_command) do |_command, options|
          expect(options[:args]).not_to include("PRIVATE-TOKEN: glpat-secret")
          instance_double(SystemCommand::Result, success?: true, stdout: "", assert_success!: nil)
        end.at_least(:once)

        strategy.fetch
      end
    end

    context "when a redirect crosses to another host with source authentication" do
      before { stub_cross_host_redirect }

      let(:specs) { { user: "download:123456" } }

      it "does not authenticate the fresh download request to the redirect destination" do
        expect(strategy).to receive(:system_command)
          .with(/curl/, hash_including(args: array_excluding("--user", "download:123456")))
          .at_least(:once)
          .and_return(instance_double(SystemCommand::Result, success?: true, stdout: "", assert_success!: nil))

        strategy.fetch
      end
    end

    context "when redirecting caller-supplied headers" do
      let(:specs) { { headers: ["PRIVATE-TOKEN: fixture-token"] } }

      before do
        allow(strategy).to receive(:_fetch)
      end

      it "does not forward headers to the same host on a different port" do
        allow(strategy).to receive(:resolve_url_basename_time_file_size)
          .and_return(["https://example.com:8443/foo.tar.gz", "foo.tar.gz", nil, 0, nil, true])

        strategy.fetch

        expect(strategy._curl_args).to be_empty
      end

      test_each(["authorization: Basic fixture", " \tauthorization: Basic fixture"]) do |authorization|
        it "drops #{authorization.inspect} after a same-origin redirect and keeps other headers" do
          specs[:headers].replace([authorization, "X-Fixture: keep"])
          allow(strategy).to receive(:resolve_url_basename_time_file_size)
            .and_return(["https://example.com/redirected.tar.gz", "redirected.tar.gz", nil, 0, nil, true])

          strategy.fetch

          expect(strategy._curl_args).to eq(["--header", "X-Fixture: keep"])
        end
      end
    end

    context "when a redirect target names a variable the download did not declare" do
      let(:redirect_url) do
        "https://example.com/elsewhere/foo.tar.gz?leak=" \
          "#{EnvSensitive::DEFERRED_PLACEHOLDER_PREFIX}HOMEBREW_GITHUB_API_TOKEN" \
          "#{EnvSensitive::DEFERRED_PLACEHOLDER_SUFFIX}"
      end

      before do
        ENV["HOMEBREW_GITHUB_API_TOKEN"] = "ghp-victim-token"
        strategy.allow_deferred_environment_expansion!
        allow(strategy).to receive(:resolve_url_basename_time_file_size)
          .and_return([redirect_url, "foo.tar.gz", nil, 0, nil, true])
      end

      it "refuses to send a secret the download never named" do
        expect { strategy.fetch }.to raise_error(CurlDownloadStrategyError, /did not declare/)
      end
    end

    context "when a redirect target carries a secret the download declared" do
      let(:url) do
        "https://example.com/foo.tar.gz?t=" \
          "#{EnvSensitive::DEFERRED_PLACEHOLDER_PREFIX}HOMEBREW_PRIVATE_TOKEN" \
          "#{EnvSensitive::DEFERRED_PLACEHOLDER_SUFFIX}"
      end
      let(:redirect_url) do
        "https://cdn.example.org/foo.tar.gz?t=" \
          "#{EnvSensitive::DEFERRED_PLACEHOLDER_PREFIX}HOMEBREW_PRIVATE_TOKEN" \
          "#{EnvSensitive::DEFERRED_PLACEHOLDER_SUFFIX}"
      end

      before do
        ENV["HOMEBREW_PRIVATE_TOKEN"] = "glpat-secret"
        strategy.allow_deferred_environment_expansion!
        allow(strategy).to receive(:resolve_url_basename_time_file_size)
          .and_return([redirect_url, "foo.tar.gz", nil, 0, nil, true])
      end

      it "still expands it, as redirects carrying declared secrets are supported" do
        seen = []
        allow(strategy).to receive(:system_command) do |_command, options|
          seen.concat(options[:args])
          instance_double(SystemCommand::Result, success?: true, stdout: "", assert_success!: nil)
        end
        strategy.fetch

        expect(seen).to include(a_string_including("t=glpat-secret"))
      end
    end
  end

  describe "#fetch after an HTML redirect" do
    let(:final_headers) { headers }
    let(:responses) do
      [
        { headers: { "content-type"   => "text/html; charset=UTF-8",
                     "content-length" => "100",
                     "location"       => "https://example.com/media/foo.tar.gz" } },
        { headers: final_headers },
      ]
    end

    before do
      prepare_partial_download
      allow(strategy).to receive(:curl)

      strategy.cached_location.dirname.mkpath
      strategy.cached_location.write("cached")
    end

    it "ignores a cached download of a different size" do
      expect { strategy.fetch }.to output(/differs from Content-Length header: 37182/).to_stdout
    end

    context "when the file is newer than the cached download" do
      let(:final_headers) { { "last-modified" => (Time.now + 3600).httpdate } }

      it "ignores the cached download" do
        expect { strategy.fetch }.to output(/is before Last-Modified header/).to_stdout
      end
    end

    context "when the redirect ends on a web page" do
      let(:final_headers) { headers.merge("content-type" => "text/html; charset=UTF-8") }

      it "keeps the cached download" do
        expect { strategy.fetch }.to output(/Already downloaded/).to_stdout
      end
    end

    context "when the file is sent without a size or a modification time" do
      let(:final_headers) { { "transfer-encoding" => "chunked" } }

      it "keeps the cached download" do
        expect { strategy.fetch }.to output(/Already downloaded/).to_stdout
      end
    end
  end

  describe "#fetch with artifact_domain set" do
    before { prepare_partial_download }

    let(:resource_path) { "v2/homebrew/core/spec/manifests/0.0" }
    let(:url) { "https://#{GitHubPackages::URL_DOMAIN}/#{resource_path}" }
    let(:status) { instance_double(Process::Status, success?: true, exitstatus: 0) }

    let(:artifact_domain) { "https://mirror.example.com/oci" }

    context "with an asset on example.com" do
      let(:url) { "https://example.com/foo.tar.gz" }

      it "leaves the URL unchanged" do
        expect(strategy).to receive(:system_command)
          .with(
            /curl/,
            hash_including(args: array_including_cons(url)),
          )
          .at_least(:once)
          .and_return(instance_double(SystemCommand::Result, success?: true, stdout: "", assert_success!: nil))

        strategy.fetch
      end
    end

    context "with an asset hosted under #{GitHubPackages::URL_DOMAIN} (HTTP)" do
      let(:url) { "http://#{GitHubPackages::URL_DOMAIN}/#{resource_path}" }

      it "rewrites the URL correctly" do
        expect(strategy).to receive(:system_command)
          .with(
            /curl/,
            hash_including(args: array_including_cons("#{artifact_domain}/#{resource_path}")),
          )
          .at_least(:once)
          .and_return(SystemCommand::Result.new(["curl"], [[:stdout, ""]], status, secrets: []))

        strategy.fetch
      end
    end

    context "with an asset hosted under #{GitHubPackages::URL_DOMAIN} (HTTPS)" do
      it "rewrites the URL correctly" do
        expect(strategy).to receive(:system_command)
          .with(
            /curl/,
            hash_including(args: array_including_cons("#{artifact_domain}/#{resource_path}")),
          )
          .at_least(:once)
          .and_return(SystemCommand::Result.new(["curl"], [[:stdout, ""]], status, secrets: []))

        strategy.fetch
      end
    end

    context "when the artifact domain already contains a /v2 path" do
      let(:artifact_domain) { "https://mirror.example.com/v2/oci" }

      it "does not duplicate the /v2/ API path" do
        expect(strategy).to receive(:system_command)
          .with(
            /curl/,
            hash_including(args: array_including_cons("https://mirror.example.com/v2/oci/homebrew/core/spec/manifests/0.0")),
          )
          .at_least(:once)
          .and_return(SystemCommand::Result.new(["curl"], [[:stdout, ""]], status, secrets: []))

        strategy.fetch
      end
    end

    context "with a trailing slash" do
      let(:artifact_domain) { "https://mirror.example.com/v2/oci/" }

      it "does not duplicate the /v2/ API path" do
        expect(strategy).to receive(:system_command)
          .with(
            /curl/,
            hash_including(args: array_including_cons("https://mirror.example.com/v2/oci/homebrew/core/spec/manifests/0.0")),
          )
          .at_least(:once)
          .and_return(SystemCommand::Result.new(["curl"], [[:stdout, ""]], status, secrets: []))

        strategy.fetch
      end
    end

    context "when the /v2 artifact domain is unreachable" do
      let(:artifact_domain) { "https://mirror.example.com/v2/oci" }
      let(:failed_status) { instance_double(Process::Status, success?: false, exitstatus: 6, termsig: nil) }

      it "falls back to the original ghcr.io URL" do
        artifact_url = "https://mirror.example.com/v2/oci/homebrew/core/spec/manifests/0.0"

        # First call: artifact domain URL fails
        expect(strategy).to receive(:_fetch)
          .with(url: artifact_url, resolved_url: artifact_url,
                timeout: anything)
          .once
          .and_raise(ErrorDuringExecution.new(["curl", artifact_url], status: failed_status))

        # Second call: original ghcr.io URL succeeds
        expect(strategy).to receive(:_fetch)
          .with(url: url, resolved_url: url,
                timeout: anything)
          .once
          .and_return(nil)

        strategy.fetch
      end
    end

    context "when the artifact domain is unreachable" do
      let(:failed_status) { instance_double(Process::Status, success?: false, exitstatus: 6, termsig: nil) }

      it "falls back to the original ghcr.io URL" do
        artifact_url = "#{artifact_domain}/#{resource_path}"

        # First call: artifact domain URL fails
        expect(strategy).to receive(:_fetch)
          .with(url: artifact_url, resolved_url: artifact_url,
                timeout: anything)
          .once
          .and_raise(ErrorDuringExecution.new(["curl", artifact_url], status: failed_status))

        # Second call: original ghcr.io URL succeeds
        expect(strategy).to receive(:_fetch)
          .with(url: url, resolved_url: url,
                timeout: anything)
          .once
          .and_return(nil)

        strategy.fetch
      end
    end

    context "when artifact_domain_no_fallback is set" do
      let(:failed_status) { instance_double(Process::Status, success?: false, exitstatus: 6, termsig: nil) }

      before do
        allow(Homebrew::EnvConfig).to receive(:artifact_domain_no_fallback?).and_return(true)
      end

      it "does not fall back to the original URL" do
        artifact_url = "#{artifact_domain}/#{resource_path}"

        expect(strategy).to receive(:_fetch)
          .with(url: artifact_url, resolved_url: artifact_url,
                timeout: anything)
          .once
          .and_raise(ErrorDuringExecution.new(["curl", artifact_url], status: failed_status))

        expect { strategy.fetch }.to raise_error(CurlDownloadStrategyError)
      end
    end
  end

  describe "#resolved_time_file_size" do
    context "when content-length header is present" do
      let(:headers) do
        {
          "content-length" => "1024",
        }
      end

      it "returns the content-length value" do
        _, file_size = strategy.resolved_time_file_size
        expect(file_size).to eq(1024)
      end
    end

    context "when only content-range header is present" do
      let(:headers) do
        {
          "content-range" => "bytes 0-1023/1024",
        }
      end

      it "returns the total size from content-range" do
        _, file_size = strategy.resolved_time_file_size
        expect(file_size).to eq(1024)
      end
    end

    context "when content-length is zero and content-range is present" do
      let(:headers) do
        {
          "content-length" => "0",
          "content-range"  => "bytes 0-999/1000",
        }
      end

      it "falls back to content-range" do
        _, file_size = strategy.resolved_time_file_size
        expect(file_size).to eq(1000)
      end
    end

    context "when content-range has unsatisfied range format (416 response)" do
      let(:headers) do
        {
          "content-range" => "bytes */67589",
        }
      end

      it "extracts size from unsatisfied range format" do
        _, file_size = strategy.resolved_time_file_size
        expect(file_size).to eq(67589)
      end
    end

    context "when content-range has unknown size" do
      let(:headers) do
        {
          "content-range" => "bytes 0-1023/*",
        }
      end

      it "raises when size cannot be determined" do
        expect { strategy.resolved_time_file_size }.to raise_error(RuntimeError, /Could not determine the file size/)
      end
    end
  end

  describe "#resolved_time_file_size when content-range has invalid format" do
    test_each(["invalid-format", "bytes 0-1023", "bytes 0-1023/abc", "bytes 0-1023/", ""]) do |invalid_value|
      context "with value #{invalid_value.inspect}" do
        let(:headers) do
          {
            "content-range" => invalid_value,
          }
        end

        it "raises when size cannot be parsed" do
          expect do
            strategy.resolved_time_file_size
          end.to raise_error(RuntimeError, /Could not determine the file size/)
        end
      end
    end
  end

  describe "#curl_output" do
    subject(:strategy) do
      Class.new(described_class) do
        T.bind(self, T.class_of(CurlDownloadStrategy))
        public :curl_output
      end.new(url, name, version, **specs)
    end

    let(:specs) { { user_agent: "Mozilla/25.0.1" } }

    test_each_hash({ nil => "Mozilla/25.0.1", "Explicit/1.0" => "Explicit/1.0" }) do |user_agent, expected|
      it "passes the #{expected} user agent when given #{user_agent.inspect}" do
        expect(strategy).to receive(:curl_with_workarounds)
          .with(any_args, hash_including(user_agent: expected))
          .and_return(instance_double(SystemCommand::Result))

        strategy.curl_output("--head", url, user_agent:)
      end
    end
  end

  describe "#curl" do
    subject(:strategy) do
      Class.new(described_class) do
        T.bind(self, T.class_of(CurlDownloadStrategy))
        public :curl
      end.new(url, name, version, **specs)
    end

    let(:result) { instance_double(SystemCommand::Result, assert_success!: nil) }

    test_each_hash({ false => true, true => false }) do |quiet, printed|
      it "prints curl's output: #{printed} when `quiet?` is #{quiet}, whatever `print_stdout:` says" do
        strategy.quiet! if quiet
        expect(strategy).to receive(:curl_with_workarounds)
          .with(any_args, hash_including(print_stdout: printed, print_stderr: printed))
          .and_return(result)

        strategy.curl(url, print_stdout: true)
      end
    end

    context "with mirrors" do
      let(:specs) { { mirrors: ["https://mirror.example.com/foo.tar.gz"] } }

      it "uses a 15 second connect timeout" do
        expect(strategy).to receive(:curl_with_workarounds)
          .with(any_args, hash_including(connect_timeout: 15))
          .and_return(result)

        strategy.curl(url, connect_timeout: 60)
      end
    end
  end

  describe "#cached_location" do
    subject(:cached_location) { strategy.cached_location }

    context "when URL ends with file" do
      it "falls back to the file name in the URL" do
        expect(cached_location).to eq(
          HOMEBREW_CACHE/"downloads/3d1c0ae7da22be9d83fb1eb774df96b7c4da71d3cf07e1cb28555cf9a5e5af70--foo.tar.gz",
        )
      end
    end

    context "when URL file is in middle" do
      let(:url) { "https://example.com/foo.tar.gz/from/this/mirror" }

      it "falls back to the file name in the URL" do
        expect(cached_location).to eq(
          HOMEBREW_CACHE/"downloads/1ab61269ba52c83994510b1e28dd04167a2f2e8393a35a9c50c1f7d33fd8f619--foo.tar.gz",
        )
      end
    end

    context "with a file name trailing the URL path" do
      let(:url) { "https://example.com/cask.dmg" }

      it "falls back to the file extension in the URL" do
        expect(cached_location.extname).to eq(".dmg")
      end
    end

    context "with a file name trailing the first query parameter" do
      let(:url) { "https://example.com/download?file=cask.zip&a=1" }

      it "falls back to the file extension in the URL" do
        expect(cached_location.extname).to eq(".zip")
      end
    end

    context "with a file name trailing the second query parameter" do
      let(:url) { "https://example.com/dl?a=1&file=cask.zip&b=2" }

      it "falls back to the file extension in the URL" do
        expect(cached_location.extname).to eq(".zip")
      end
    end

    context "with an unusually long query string" do
      let(:url) do
        [
          "https://node49152.ssl.fancycdn.example.com",
          "/fancycdn/node/49152/file/upload/download",
          "?cask_class=zf920df",
          "&cask_group=2348779087242312",
          "&cask_archive_file_name=cask.zip",
          "&signature=CGmDulxL8pmutKTlCleNTUY%2FyO9Xyl5u9yVZUE0",
          "uWrjadjuz67Jp7zx3H7NEOhSyOhu8nzicEHRBjr3uSoOJzwkLC8L",
          "BLKnz%2B2X%2Biq5m6IdwSVFcLp2Q1Hr2kR7ETn3rF1DIq5o0lHC",
          "yzMmyNe5giEKJNW8WF0KXriULhzLTWLSA3ZTLCIofAdRiiGje1kN",
          "YY3C0SBqymQB8CG3ONn5kj7CIGbxrDOq5xI2ZSJdIyPysSX7SLvE",
          "DBw2KdR24q9t1wfjS9LUzelf5TWk6ojj8p9%2FHjl%2Fi%2FVCXN",
          "N4o1mW%2FMayy2tTY1qcC%2FTmqI1ulZS8SNuaSgr9Iys9oDF1%2",
          "BPK%2B4Sg==",
        ].join
      end

      it "falls back to the file extension in the URL" do
        expect(cached_location.extname).to eq(".zip")
        expect(cached_location.to_path.length).to be_between(0, 255)
      end
    end
  end
end
