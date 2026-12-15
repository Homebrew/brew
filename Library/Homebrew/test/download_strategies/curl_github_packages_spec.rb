# typed: true
# frozen_string_literal: true

require "download_strategy"

RSpec.describe CurlGitHubPackagesDownloadStrategy do
  subject(:strategy) { described_class.new(url, "foo", "1.2.3", **specs) }

  let(:url) { "https://#{GitHubPackages::URL_DOMAIN}/v2/homebrew/core/spec_test/manifests/1.2.3" }
  let(:specs) { { headers: ["Accept: application/vnd.oci.image.index.v1+json"] } }
  let(:authorization) { nil }
  let(:head_response) do
    <<~HTTP
      HTTP/2 200\r
      content-length: 12671\r
      content-type: application/vnd.oci.image.index.v1+json\r
      docker-content-digest: sha256:7d752ee92d9120e3884b452dce15328536a60d468023ea8e9f4b09839a5442e5\r
      docker-distribution-api-version: registry/2.0\r
      etag: "sha256:7d752ee92d9120e3884b452dce15328536a60d468023ea8e9f4b09839a5442e5"\r
      date: Sun, 02 Apr 2023 22:45:08 GMT\r
      x-github-request-id: 8814:FA5A:14DAFB5:158D7A2:642A0574\r
    HTTP
  end

  describe "#_curl_args" do
    before { stub_const("HOMEBREW_GITHUB_PACKAGES_AUTH", "Bearer dead-beef-cafe") }

    it "sends the caller's headers alongside the authorization header" do
      expect(strategy._curl_args)
        .to eq(["--header", "Accept: application/vnd.oci.image.index.v1+json",
                "--header", "Authorization: Bearer dead-beef-cafe"])
    end
  end

  describe "#fetch" do
    before do
      stub_const("HOMEBREW_GITHUB_PACKAGES_AUTH", authorization) if authorization.present?

      allow(strategy).to receive(:curl_version).and_return(Version.new("8.7.1"))

      allow(strategy).to receive(:system_command)
        .with(
          /curl/,
          hash_including(args: array_including("--head")),
        )
        .twice
        .and_return(instance_double(
                      SystemCommand::Result,
                      success?:    true,
                      exit_status: instance_double(Process::Status, exitstatus: 0),
                      stdout:      head_response,
                    ))

      strategy.temporary_path.dirname.mkpath
      FileUtils.touch strategy.temporary_path
    end

    it "calls curl with anonymous authentication headers", :aggregate_failures do
      expect(strategy).to receive(:system_command) do |_command, options|
        expect(options).to include({ input: "Authorization: Bearer QQ==\n", args: exclude("--max-redirs") })
        instance_double(SystemCommand::Result, success?: true, stdout: "", assert_success!: nil)
      end.at_least(:once)
      strategy.fetch
    end

    context "with GitHub Packages authentication defined" do
      let(:authorization) { "Bearer dead-beef-cafe" }

      let(:command_call) do
        receive(:system_command)
          .with(
            /curl/,
            hash_including(input: "Authorization: #{authorization}\n"),
          )
          .at_least(:once)
          .and_return(instance_double(SystemCommand::Result, success?: true, stdout: "", assert_success!: nil))
      end

      it "calls curl with the provided header value" do
        expect(strategy).to command_call

        strategy.fetch
      end
    end
  end

  describe "#cached_location" do
    let(:url) do
      checksum = "d7b9f4e8bf83608b71fe958a99f19f2e5e68bb2582965d32e41759c24f1aef97"
      "https://#{GitHubPackages::URL_DOMAIN}/v2/homebrew/core/foo/blobs/sha256:#{checksum}"
    end
    let(:specs) { { bottle: true } }

    it "uses the resolved basename without discovering existing cache files", :aggregate_failures do
      strategy.resolved_basename = "foo--1.2.3.arm64_ventura.bottle.tar.gz"

      expect(Pathname).not_to receive(:glob)

      expect(strategy.cached_location)
        .to eq(HOMEBREW_CACHE/"downloads/#{Digest::SHA256.hexdigest(url)}--foo--1.2.3.arm64_ventura.bottle.tar.gz")
    end

    shared_context "with an existing resolved cache location" do
      let(:url) { "https://#{GitHubPackages::URL_DOMAIN}/v2/homebrew/core/foo/manifests/1.2.3" }

      let(:specs) { {} }

      let(:strategies) do
        (1..100).map do |index|
          url = "https://#{GitHubPackages::URL_DOMAIN}/v2/homebrew/core/foo#{index}/manifests/1.2.3"
          strategy = described_class.new(url, "foo#{index}", "1.2.3", **specs)
          strategy.resolved_basename = "foo#{index}-1.2.3.bottle_manifest.json"
          cached_location = HOMEBREW_CACHE/"downloads/#{Digest::SHA256.hexdigest(url)}--foo#{index}-1.2.3.bottle_manifest.json"
          cached_location.dirname.mkpath
          cached_location.write("cached")
          strategy
        end
      end
    end

    context "with an existing resolved cache location" do
      include_context "with an existing resolved cache location"

      it "does not discover cache files for 100 cached manifests" do
        strategies
        expect(Pathname).not_to receive(:glob)

        strategies.each(&:cached_location)
      end
    end

    context "with an existing resolved cache location without discovering cache files" do
      include_context "with an existing resolved cache location"

      before { strategy.resolved_basename = "foo-1.2.3.bottle_manifest.json" }

      it "uses it", :aggregate_failures do
        cached_location = HOMEBREW_CACHE/"downloads/#{Digest::SHA256.hexdigest(url)}--foo-1.2.3.bottle_manifest.json"
        cached_location.dirname.mkpath
        cached_location.write("cached")

        expect(Pathname).not_to receive(:glob)

        expect(strategy.cached_location).to eq(cached_location)
      end
    end

    context "with a cached download using another basename" do
      let(:url) { "https://#{GitHubPackages::URL_DOMAIN}/v2/homebrew/core/foo/manifests/1.2.4" }
      let(:specs) { {} }

      it "uses generic cache discovery" do
        strategy.resolved_basename = "foo-1.2.4.bottle_manifest.json"
        cached_location = HOMEBREW_CACHE/"downloads/#{Digest::SHA256.hexdigest(url)}--server-filename.json"
        cached_location.dirname.mkpath
        cached_location.write("cached")

        expect(strategy.cached_location).to eq(cached_location)
      end
    end

    context "with a custom cache" do
      let(:cache) { HOMEBREW_CACHE/"custom-cache" }
      let(:specs) { { bottle: true, cache: } }

      it "keeps cached downloads under HOMEBREW_CACHE downloads", :aggregate_failures do
        strategy.resolved_basename = "foo--1.2.3.arm64_ventura.bottle.tar.gz"

        expect(strategy.cached_location)
          .to eq(HOMEBREW_CACHE/"downloads/#{Digest::SHA256.hexdigest(url)}--foo--1.2.3.arm64_ventura.bottle.tar.gz")
        expect(strategy.symlink_location.dirname).to eq(cache)
      end
    end

    context "with mirrors" do
      let(:specs) { { bottle: true, mirrors: ["https://mirror.example/foo.tar.gz"] } }

      it "uses generic cache discovery" do
        strategy.resolved_basename = "foo--1.2.3.arm64_ventura.bottle.tar.gz"

        expect(Pathname).to receive(:glob).and_call_original

        strategy.cached_location
      end
    end
  end
end
