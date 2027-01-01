# typed: true
# frozen_string_literal: true

require "download_queue"
require "download_strategy"

RSpec.describe CurlDownloadStrategy do
  sig { returns(CurlDownloadStrategy) }
  subject(:strategy) { described_class.new(url, name, version, **specs) }

  def name = "foo"
  def url = "https://example.com/foo.tar.gz"
  let(:specs) { { user: "download:123456" } }
  let(:headers) do
    {
      "accept-ranges"  => "bytes",
      "content-length" => "37182",
    }
  end
  let(:responses) { [{ headers: }] }

  def version = "1.2.3"
  def artifact_domain = nil

  before do
    allow(strategy).to receive(:curl_version).and_return(Version.new("8.15.0"))
    allow(strategy).to receive(:curl_headers).with(any_args)
                                             .and_return({ responses: })
  end

  it "parses the opts and sets the corresponding args" do
    expect(strategy._curl_args).to eq(["--user", "download:123456"])
  end

  test_each([
    ["attachment; filename=plain.zip; filename*=UTF-8''dir%2Ffoo+bar.zip", "foo+bar.zip"],
    ["attachment; filename=plain.zip; filename*=UTF-8''bad%00.zip", "plain.zip"],
    ["attachment; filename=plain.zip; filename*=UTF-8''bad%FF.zip", "plain.zip"],
    ["attachment; filename=plain.zip; filename*=UTF-8''bad%ZZ.zip", "plain.zip"],
    ["attachment; filename=plain.zip; creation-date=invalid", "plain.zip"],
    ['attachment; filename="../a;b.zip";', "a;b.zip"],
    ['attachment; filename=".."', "foo.tar.gz"],
  ]) do |header, expected|
    it "resolves a safe basename for #{header}" do
      headers["content-disposition"] = header
      expect(strategy.basename.to_s).to eq(expected)
    end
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
    let(:specs) { { headers: ["Authorization: token test-token"] } }

    before do
      ENV.delete("HOMEBREW_CURL_VERSION")
      allow(strategy).to receive(:curl_version).and_call_original
      allow(strategy).to receive(:curl_headers).and_call_original
      allow(strategy).to receive(:curl_path).and_return("/usr/bin/curl")
      result = instance_double(SystemCommand::Result, success?: true, stdout: "curl 8.7.1")
      allow(strategy).to receive(:system_command)
        .with(/curl/, hash_including(args: array_including("-V"), input: ""))
        .and_return(result)
    end

    it "probes the version without download headers before passing them through standard input" do
      expect(strategy).to receive(:system_command)
        .with(/curl/, hash_including(args:  array_including(url, "--header", "@-"),
                                     input: "Authorization: token test-token\n"))
        .at_least(:once)
        .and_return(instance_double(SystemCommand::Result, success?: true, stdout: ""))

      strategy.basename
    end
  end

  context "with a deferred HOMEBREW_ secret in a header" do
    let(:specs) { { headers: [header] } }
    let(:header) do
      ENV["HOMEBREW_PRIVATE_TOKEN"] = "glpat-secret"
      ENV.clear_sensitive_environment_for_eval! { "PRIVATE-TOKEN: #{ENV.fetch("HOMEBREW_PRIVATE_TOKEN", nil)}" }
    end

    after { ENV.delete("HOMEBREW_PRIVATE_TOKEN") }

    it "does not expand the placeholder outside Downloadable#fetch", :aggregate_failures do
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

    let(:command_call) do
      receive(:system_command).with(/curl/, hash_including(args: array_including(url)))
                              .at_least(:once)
                              .and_return(instance_double(SystemCommand::Result, success?: true,
      stdout: "", assert_success!: nil))
    end

    after { ENV.delete("HOMEBREW_PRIVATE_TOKEN") }

    it "does not expand the placeholder outside Downloadable#fetch", :aggregate_failures do
      expect(url).to include(EnvSensitive::DEFERRED_PLACEHOLDER_PREFIX)
      expect(strategy).to command_call

      strategy.temporary_path.dirname.mkpath
      FileUtils.touch strategy.temporary_path
      strategy.fetch
    end
  end

  def write_curl_output(args, flag, content)
    index = args.index(flag)
    File.write(args.fetch(index + 1), content) if index
  end

  context "with the filename only in the GET response" do
    let(:resource) { Resource.new(name) }

    let(:requests) { [] }

    before do
      resource.url(url)
      resource.sha256(Digest::SHA256.hexdigest("archive"))
      responses = {
        "HEAD" => "HTTP/1.1 200 OK\r\n\r\n",
        "GET"  => "HTTP/1.1 200 OK\r\nContent-Disposition: attachment; filename=release.zip\r\n\r\n",
      }
      allow(resource.downloader).to receive_messages(curl_path: "/usr/bin/curl", curl_version: Version.new("8.10"))
      allow(resource.downloader).to receive(:system_command) do |_, args:, **|
        head = args.include?("--head") && args.exclude?("GET")
        requests << (head ? "HEAD" : "GET")
        headers = responses.fetch(requests.last)
        write_curl_output(args, "--output", "archive")
        write_curl_output(args, "--dump-header", headers)
        instance_double(SystemCommand::Result, success?: true, assert_success!: nil, stdout: headers)
      end
    end

    it "uses the archive GET to resolve a queued download's filename missing from HEAD" do
      queue = Homebrew::DownloadQueue.new
      queue.enqueue(resource)
      queue.fetch

      expect([requests, resource.downloader.basename.to_s, resource.cached_download.read]).to eq([
        %w[HEAD GET], "release.zip", "archive"
      ])
    ensure
      queue&.shutdown
    end
  end

  context "when another download is still running after the wait limit" do
    before do
      stub_const("DownloadLock::MAX_WAIT_SECONDS", 0)
      prepare_partial_download
      allow(strategy).to receive(:system_command)
        .and_return(instance_double(SystemCommand::Result, success?: true, stdout: "", assert_success!: nil))
    end

    it "continues if only the URL is the same" do
      DownloadLock.new(strategy.cache_prefix).with_lock do
        expect { strategy.fetch }.to output(/Waiting for another Homebrew process/).to_stderr
      end
    end

    it "fails if the incomplete file is the same" do
      DownloadLock.new(strategy.temporary_path).with_lock do
        expect { strategy.fetch }.to raise_error(OperationInProgressError)
      end
    end
  end

  describe "#fetch with a timeout and no cached download" do
    let(:start_time) { Time.at(1_700_000_000) }

    before do
      allow(Time).to receive(:now).and_return(start_time)
      allow(strategy).to receive(:curl_headers).and_raise(Timeout::Error)
    end

    it "bounds the request used to resolve the cache filename", :aggregate_failures do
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

      it "does not try a mirror after a local write failure", :aggregate_failures do
        expect(strategy).to receive(:curl).once
                                          .and_raise(ErrorDuringExecution.new(["curl", url], status: 23))

        expect { strategy.fetch }.to raise_error(DownloadWriteError)
      end
    end

    context "with default arguments" do
      let(:args) do
        [
          "--remote-time",
          "--output", an_instance_of(String),
          # example.com supports partial requests.
          "--continue-at", "-",
          "--location",
          url,
          an_instance_of(Hash)
        ]
      end

      it "calls curl with partial download support" do
        expect(strategy).to receive(:curl).with(*args)
        strategy.fetch
      end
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
      let(:token_args) { [] }
      let(:header) do
        ENV["HOMEBREW_PRIVATE_TOKEN"] = "glpat-secret"
        ENV.clear_sensitive_environment_for_eval! { "PRIVATE-TOKEN: #{ENV.fetch("HOMEBREW_PRIVATE_TOKEN", nil)}" }
      end

      before do
        strategy.allow_deferred_environment_expansion!
        allow(strategy).to receive(:system_command) do |_command, options|
          token_args << options[:args] if options[:args].include?("PRIVATE-TOKEN: glpat-secret")

          instance_double(SystemCommand::Result, success?: true, stdout: "", assert_success!: nil)
        end
      end

      after { ENV.delete("HOMEBREW_PRIVATE_TOKEN") }

      it "keeps location handling but refuses redirects while sending caller-supplied headers" do
        strategy.fetch

        expect(token_args).to be_present.and all(include("--location", "--max-redirs", "0"))
      end
    end

    context "when a redirect crosses to another host" do
      let(:specs) { { headers: ["PRIVATE-TOKEN: glpat-secret"] } }

      before { stub_cross_host_redirect }

      it "does not forward caller-supplied headers to the new host", :aggregate_failures do
        expect(strategy).to receive(:system_command).at_least(:once) do |_command, options|
          expect(options[:args]).not_to include("PRIVATE-TOKEN: glpat-secret")
          instance_double(SystemCommand::Result, success?: true, stdout: "", assert_success!: nil)
        end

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

  describe "#fetch with a custom strategy that cannot resolve the URL" do
    subject(:strategy) do
      Class.new(described_class) do
        T.bind(self, T.class_of(CurlDownloadStrategy))

        private

        def resolve_url_basename_time_file_size(url, timeout: nil)
          raise ErrorDuringExecution.new(["curl", url], status: 22)
        end
      end.new(url, name, version, **specs)
    end

    it "keeps the cached download" do
      cached_download = HOMEBREW_CACHE/"downloads/#{Digest::SHA256.hexdigest(url)}--foo.tar.gz"
      cached_download.dirname.mkpath
      cached_download.write("cached")

      expect { strategy.fetch }.to output(/Already downloaded: #{Regexp.escape(cached_download.to_s)}/).to_stdout
    end
  end

  describe "#fetch with artifact_domain set" do
    before { prepare_partial_download }

    def resource_path = "v2/homebrew/core/spec/manifests/0.0"
    let(:url) { "https://#{GitHubPackages::URL_DOMAIN}/#{resource_path}" }

    def status = instance_double(Process::Status, success?: true, exitstatus: 0)

    def artifact_domain = "https://mirror.example.com/oci"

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

    def failed_status = instance_double(Process::Status, success?: false, exitstatus: 6, termsig: nil)

    context "when the /v2 artifact domain is unreachable" do
      let(:artifact_domain) { "https://mirror.example.com/v2/oci" }

      it "falls back to the original ghcr.io URL", :aggregate_failures do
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
      it "falls back to the original ghcr.io URL", :aggregate_failures do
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
      before do
        allow(Homebrew::EnvConfig).to receive(:artifact_domain_no_fallback?).and_return(true)
      end

      it "does not fall back to the original URL", :aggregate_failures do
        artifact_url = "#{artifact_domain}/#{resource_path}"

        expect(strategy).to receive(:_fetch).with(url: artifact_url, resolved_url: artifact_url,
                                                  timeout: anything)
                                            .once
                                            .and_raise(ErrorDuringExecution.new(["curl", artifact_url],
                                                                                status: failed_status))

        expect { strategy.fetch }.to raise_error(CurlDownloadStrategyError)
      end
    end
  end

  describe "#fetched_size" do
    let(:specs) { {} }
    let(:download_prefix) { strategy.cache_prefix.to_s }

    before { strategy.cache_prefix.dirname.mkpath }

    it "is nil before the download starts" do
      expect(strategy.fetched_size).to be_nil
    end

    it "is the size of an incomplete download whose file name is not yet known" do
      File.write("#{download_prefix}.incomplete", "partial")

      expect(strategy.fetched_size).to eq(7)
    end

    it "is the size of an incomplete download named by an earlier version of brew" do
      File.write("#{download_prefix}--foo.tar.gz.incomplete", "partial")

      expect(strategy.fetched_size).to eq(7)
    end

    it "is the size of a completed download" do
      File.write("#{download_prefix}--foo.tar.gz", "complete")

      expect(strategy.fetched_size).to eq(8)
    end
  end

  describe "#total_size" do
    before do
      prepare_partial_download
      allow(strategy).to receive(:curl)
      strategy.quiet!
    end

    it "is the Content-Length of a fetched download", :aggregate_failures do
      expect(strategy.total_size).to be_nil

      strategy.fetch

      expect(strategy.total_size).to eq(37_182)
    end
  end

  describe "#resolved_time_file_size" do
    context "when the last-modified header is not a date" do
      let(:headers) { { "content-length" => "1024", "last-modified" => "not a date" } }

      it "returns no modification time" do
        expect(strategy.resolved_time_file_size).to eq([nil, 1024])
      end
    end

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

  describe "user agent" do
    let(:specs) { { user_agent: "Mozilla/25.0.1" } }

    def expect_user_agent(user_agent)
      expect(strategy).to receive(:curl_with_workarounds)
        .with(any_args, hash_including(user_agent:))
        .at_least(:once)
        .and_return(instance_double(SystemCommand::Result, success?: true, stdout: ""))
    end

    it "is sent when resolving the filename" do
      allow(strategy).to receive(:curl_headers).and_call_original
      expect_user_agent("Mozilla/25.0.1")

      strategy.basename
    end

    context "when a custom strategy passes its own" do
      subject(:strategy) do
        Class.new(described_class) do
          def fetch(**)
            T.bind(self, CurlDownloadStrategy)
            curl_output("--head", url, user_agent: "Explicit/1.0")
          end
        end.new(url, name, version, **specs)
      end

      it "prefers the strategy's user agent" do
        expect_user_agent("Explicit/1.0")

        strategy.fetch
      end
    end
  end

  describe "#fetch output and connection options" do
    let(:result) { instance_double(SystemCommand::Result, assert_success!: nil) }

    before { prepare_partial_download }

    test_each_hash({ false => true, true => false }) do |quiet, printed|
      it "prints curl's output: #{printed} when `quiet?` is #{quiet}" do
        strategy.quiet! if quiet
        expect(strategy).to receive(:curl_with_workarounds)
          .with(any_args, hash_including(print_stdout: printed, print_stderr: printed))
          .and_return(result)

        strategy.fetch
      end
    end

    context "with mirrors" do
      let(:specs) { { mirrors: ["https://mirror.example.com/foo.tar.gz"] } }

      it "uses a 15 second connect timeout" do
        expect(strategy).to receive(:curl_with_workarounds)
          .with(any_args, hash_including(connect_timeout: 15))
          .and_return(result)

        strategy.fetch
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

    context "with an encoded file name in the Content-Disposition header" do
      let(:headers) { { "content-disposition" => "attachment; filename*=UTF-8''release%2D1.0.tar.gz" } }

      it "decodes the file name" do
        expect(cached_location.basename.to_s).to end_with("--release-1.0.tar.gz")
      end
    end

    context "with an encoded file name wrongly wrapped in quotes" do
      let(:headers) do
        { "content-disposition" => %q(attachment; filename="myapp-1.2.3.pkg"; filename*=UTF-8''"myapp-1.2.3.pkg") }
      end

      it "falls back to the plain file name" do
        expect(cached_location.basename.to_s).to end_with("--myapp-1.2.3.pkg")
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
        expect([cached_location.extname, cached_location.to_path.length]).to match([".zip", be_between(0, 255)])
      end
    end
  end
end
