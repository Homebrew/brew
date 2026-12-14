# typed: strict
# frozen_string_literal: true

require "bottle_specification"
require "test/support/fixtures/testball_bottle"

RSpec.describe Bottle do
  sig { returns(UnpackStrategy::Tar) }
  def bottle_extractor
    instance_double(UnpackStrategy::Tar).tap do |strategy|
      allow(strategy).to receive(:extract_nestedly) { |to:, **| (to/"foo/1.2.3").mkpath }
    end
  end

  describe "#compatible_locations?" do
    it "fetches tab metadata before rejecting a padded bottle", :aggregate_failures do
      tag = Utils::Bottles::Tag.from_symbol(:arm64_tahoe)
      bottle_spec = BottleSpecification.new
      bottle_spec.sha256(tag.to_sym => "deadbeef" * 8)
      bottle = described_class.new(TestballBottle.new, bottle_spec, tag)
      stub_const("HOMEBREW_PREFIX", Pathname("/short"))
      stub_const("HOMEBREW_CELLAR", HOMEBREW_PREFIX/"Cellar")
      allow(bottle).to receive(:tab_attributes).and_return(
        {},
        { "built_prefix" => tag.padded_prefix, "padded_prefix" => true },
      )
      expect(bottle).to receive(:fetch_tab).with(quiet: true)

      expect(bottle.compatible_locations?).to be true
    end
  end

  describe "#filename" do
    it "renders the bottle filename" do
      bottle_spec = BottleSpecification.new
      bottle_spec.sha256(arm64_big_sur: "deadbeef" * 8)
      tag = Utils::Bottles::Tag.from_symbol :arm64_big_sur
      bottle = described_class.new(TestballBottle.new, bottle_spec, tag)

      expect(bottle.filename.to_s).to eq("testball_bottle--0.1.arm64_big_sur.bottle.tar.gz")
    end
  end

  describe "#downloaded_and_valid?" do
    sig { returns(Bottle) }
    let(:bottle) do
      bottle_spec = BottleSpecification.new
      bottle_spec.root_url(HOMEBREW_BOTTLE_DEFAULT_DOMAIN)
      bottle_spec.sha256(cellar: :any_skip_relocation, arm64_big_sur: Digest::SHA256.hexdigest("cached"))
      described_class.new(nil, bottle_spec, Utils::Bottles::Tag.from_symbol(:arm64_big_sur),
                          name: "foo", pkg_version: PkgVersion.new(Version.new("1.2.3"), 0))
    end

    it "reuses a verified immutable GitHub Packages bottle" do
      bottle.cached_download.dirname.mkpath
      bottle.cached_download.write("cached")

      expect(bottle.downloaded_and_valid?).to be(true)
    end

    it "discards an immutable blob whose contents do not match its digest" do
      bottle.cached_download.dirname.mkpath
      bottle.cached_download.write("corrupt")

      expect { bottle.downloaded_and_valid? }.to change { bottle.cached_download.exist? }.from(true).to(false)
    end
  end

  describe "#stage" do
    around do |example|
      Dir.mktmpdir("bottle", HOMEBREW_TEMP) { |destination| Dir.chdir(destination) { example.run } }
    end

    it "rejects a bottle containing a neighbouring keg" do
      source = mktmpdir
      (source/"testball_bottle/0.1").mkpath
      (source/"neighbour/1").mkpath
      archive = mktmpdir/"bottle.tar.gz"
      system "tar", "-czf", archive.to_s, "-C", source.to_s, "testball_bottle", "neighbour"
      bottle_spec = BottleSpecification.new
      bottle_spec.sha256(arm64_big_sur: Digest::SHA256.file(archive).hexdigest)
      bottle = described_class.new(TestballBottle.new, bottle_spec, Utils::Bottles::Tag.from_symbol(:arm64_big_sur))
      bottle.cached_download.dirname.mkpath
      FileUtils.cp(archive, bottle.cached_download)

      expect { bottle.stage }.to raise_error(/Unexpected bottle contents/)
    ensure
      bottle&.clear_cache
    end

    it "verifies a cached bottle against its checksum and refetches on mismatch", :aggregate_failures do
      valid_content = "valid"
      bottle_spec = BottleSpecification.new
      bottle_spec.root_url(HOMEBREW_BOTTLE_DEFAULT_DOMAIN)
      bottle_spec.sha256(cellar: :any_skip_relocation, arm64_big_sur: Digest::SHA256.hexdigest(valid_content))
      bottle = described_class.new(nil, bottle_spec, Utils::Bottles::Tag.from_symbol(:arm64_big_sur),
                                   name: "foo", pkg_version: PkgVersion.new(Version.new("1.2.3"), 0))
      expect(bottle.downloader).not_to receive(:curl_headers)
      bottle.cached_download.dirname.mkpath
      bottle.cached_download.write("corrupt")
      allow(UnpackStrategy).to receive(:detect)
        .and_return(bottle_extractor)
      expect(bottle).to receive(:fetch) { bottle.cached_download.write(valid_content) }
      # The mismatched verification has already hashed the corrupt file, so
      # discarding it must not hash it a second time: once for the corrupt
      # file and once for the fresh download.
      expect(Digest::SHA256).to receive(:file).twice.and_call_original

      expect { bottle.stage }.to output(/Removing corrupt cached download/).to_stderr
    end

    it "removes the cached bottle when the refetched download also fails verification", :aggregate_failures do
      valid_content = "valid"
      bottle_spec = BottleSpecification.new
      bottle_spec.root_url(HOMEBREW_BOTTLE_DEFAULT_DOMAIN)
      expected_checksum = Checksum.new(Digest::SHA256.hexdigest(valid_content))
      bottle_spec.sha256(cellar: :any_skip_relocation, arm64_big_sur: expected_checksum.hexdigest)
      bottle = described_class.new(nil, bottle_spec, Utils::Bottles::Tag.from_symbol(:arm64_big_sur),
                                   name: "foo", pkg_version: PkgVersion.new(Version.new("1.2.3"), 0))
      expect(bottle.downloader).not_to receive(:curl_headers)
      bottle.cached_download.dirname.mkpath
      bottle.cached_download.write("corrupt")
      expect(bottle).to receive(:fetch) do
        bottle.cached_download.write("still corrupt")
        raise ChecksumMismatchError.new(bottle.cached_download, expected_checksum,
                                        Checksum.new(Digest::SHA256.hexdigest("still corrupt")))
      end

      expect do
        expect { bottle.stage }.to raise_error(ChecksumMismatchError)
      end.to output(/Removing corrupt cached download/).to_stderr
      expect(bottle.cached_download).not_to exist
    end

    it "does not extract a cached bottle until its checksum is verified", :aggregate_failures do
      valid_content = "valid"
      bottle_spec = BottleSpecification.new
      bottle_spec.root_url(HOMEBREW_BOTTLE_DEFAULT_DOMAIN)
      bottle_spec.sha256(cellar: :any_skip_relocation, arm64_big_sur: Digest::SHA256.hexdigest(valid_content))
      bottle = described_class.new(nil, bottle_spec, Utils::Bottles::Tag.from_symbol(:arm64_big_sur),
                                   name: "foo", pkg_version: PkgVersion.new(Version.new("1.2.3"), 0))
      bottle.cached_download.dirname.mkpath
      bottle.cached_download.write("mismatched")
      staged_content = []
      allow(UnpackStrategy).to receive(:detect) do |path, **|
        staged_content << path.read
        bottle_extractor
      end
      expect(bottle).to receive(:fetch) do
        bottle.cached_download.write(valid_content)
        bottle.verify_download_integrity(bottle.cached_download)
      end

      bottle.stage

      expect(staged_content).to eq([valid_content])
    ensure
      bottle&.clear_cache
    end

    it "extracts a verified private copy from the temporary Cellar" do
      valid_content = "valid"
      bottle_spec = BottleSpecification.new
      bottle_spec.root_url(HOMEBREW_BOTTLE_DEFAULT_DOMAIN)
      bottle_spec.sha256(cellar: :any_skip_relocation, arm64_big_sur: Digest::SHA256.hexdigest(valid_content))
      bottle = described_class.new(nil, bottle_spec, Utils::Bottles::Tag.from_symbol(:arm64_big_sur),
                                   name: "foo", pkg_version: PkgVersion.new(Version.new("1.2.3"), 0))
      bottle.cached_download.dirname.mkpath
      bottle.cached_download.write(valid_content)
      extracted = []
      allow(UnpackStrategy).to receive(:detect) do |path, **|
        extracted << [path.ascend.include?(HOMEBREW_TEMP_CELLAR), path == bottle.cached_download, path.read]
        bottle_extractor
      end

      bottle.stage

      expect(extracted).to eq([[true, false, valid_content]])
    ensure
      bottle&.clear_cache
    end
  end

  test_each([false, true]) do |queue|
    it "keeps bottle extraction intermediates in the temporary Cellar with queue=#{queue}" do
      archive = TEST_FIXTURE_DIR/"bottles/testball_bottle-0.1.yosemite.bottle.tar.gz"
      bottle_spec = BottleSpecification.new
      bottle_spec.sha256(cellar: :any_skip_relocation, arm64_big_sur: Digest::SHA256.file(archive).hexdigest)
      bottle = described_class.new(TestballBottle.new, bottle_spec, Utils::Bottles::Tag.from_symbol(:arm64_big_sur))
      bottle.cached_download.dirname.mkpath
      FileUtils.cp(archive, bottle.cached_download)
      destination = mktmpdir
      temporary_parents = []
      allow(Dir).to receive(:mktmpdir).and_wrap_original do |original, *args, &block|
        if args.first.to_s.start_with?("homebrew-unpack", "homebrew-tar")
          temporary_parents << Pathname(args.fetch(1))
        end
        original.call(*args, &block)
      end

      if queue
        bottle.stage_from_download_queue(bottle.cached_download, pour: true)
        keg = bottle.staged_path_from_download_queue
      else
        destination.cd { bottle.stage }
        keg = destination/"testball_bottle/0.1"
      end

      expect(
        protected_parents: temporary_parents.map { |parent| parent.ascend.include?(HOMEBREW_TEMP_CELLAR) },
        extracted:         (keg/"libexec/NOOP").file?,
        queued:            bottle.staged_from_download_queue?,
        snapshots:         HOMEBREW_TEMP_CELLAR.glob("verify-*"),
      ).to eq(protected_parents: [true, true], extracted: true, queued: queue, snapshots: [])
    ensure
      bottle&.purge_staged_from_download_queue
      bottle&.clear_cache
    end
  end

  describe "#stage_from_download_queue" do
    sig { params(checksum: String, content: String).returns(Bottle) }
    def cached_bottle(checksum, content)
      bottle_spec = BottleSpecification.new
      bottle_spec.root_url(HOMEBREW_BOTTLE_DEFAULT_DOMAIN)
      bottle_spec.sha256(cellar: :any_skip_relocation, arm64_big_sur: checksum)
      bottle = described_class.new(nil, bottle_spec, Utils::Bottles::Tag.from_symbol(:arm64_big_sur),
                                   name: "foo", pkg_version: PkgVersion.new(Version.new("1.2.3"), 0))
      bottle.cached_download.dirname.mkpath
      bottle.cached_download.write(content)
      bottle
    end

    it "replaces an existing marker and keg instead of trusting them" do
      staged_path = T.let(nil, T.nilable(Pathname))
      marker = T.let(nil, T.nilable(Pathname))
      valid_content = "valid"
      bottle = cached_bottle(Digest::SHA256.hexdigest(valid_content), valid_content)
      staged_path = bottle.staged_path_from_download_queue
      marker = bottle.staged_path_from_download_queue_marker
      staged_path.mkpath
      (staged_path/"planted").write("planted")
      FileUtils.ln_s(staged_path, marker)
      allow(UnpackStrategy).to receive(:detect).and_return(bottle_extractor)

      bottle.stage_from_download_queue(bottle.cached_download, pour: true)

      expect([(staged_path/"planted").exist?, marker.symlink? && marker.readlink == staged_path]).to eq([false, true])
    ensure
      FileUtils.rm_f(marker) if marker
      FileUtils.rm_r(staged_path) if staged_path&.directory?
      bottle&.clear_cache
    end

    it "accepts only a marker pointing at a real keg directory" do
      keg = T.let(nil, T.nilable(Pathname))
      marker = T.let(nil, T.nilable(Pathname))
      bottle = cached_bottle("0" * 64, "cached")
      keg = bottle.staged_path_from_download_queue
      marker = bottle.staged_path_from_download_queue_marker
      results = []
      keg.mkpath
      FileUtils.ln_s(keg, marker)
      results << bottle.staged_from_download_queue?
      FileUtils.rm(marker)
      FileUtils.ln_s(mktmpdir, marker)
      results << bottle.staged_from_download_queue?
      FileUtils.rm(marker)
      FileUtils.rm_r(keg)
      FileUtils.ln_s(mktmpdir, keg)
      FileUtils.ln_s(keg, marker)
      results << bottle.staged_from_download_queue?

      expect(results).to eq([true, false, false])
    ensure
      FileUtils.rm_f(marker) if marker
      FileUtils.rm_rf(keg) if keg
      bottle&.clear_cache
    end

    it "does not queue-stage a cached bottle until its checksum is verified", :aggregate_failures do
      valid_content = "valid"
      bottle = cached_bottle(Digest::SHA256.hexdigest(valid_content), "mismatched")
      unpack_strategy = bottle_extractor
      staged_content = []
      allow(UnpackStrategy).to receive(:detect) do |path, **|
        staged_content << path.read
        unpack_strategy
      end
      expect(bottle).to receive(:fetch) do
        bottle.cached_download.write(valid_content)
        bottle.verify_download_integrity(bottle.cached_download)
      end

      bottle.stage_from_download_queue(bottle.cached_download, pour: true)

      expect(staged_content).to eq([valid_content])
    ensure
      bottle&.clear_cache
    end

    it "downloads a corrupt cached bottle again and extracts it", :aggregate_failures do
      valid_content = "valid"
      bottle = cached_bottle(Digest::SHA256.hexdigest(valid_content), "corrupt")
      unpack_strategy = bottle_extractor
      extractions = 0
      allow(UnpackStrategy).to receive(:detect) do
        extractions += 1
        unpack_strategy
      end

      expect(bottle).to receive(:fetch) do
        bottle.cached_download.write(valid_content)
        bottle.verify_download_integrity(bottle.cached_download)
      end

      expect { bottle.stage_from_download_queue(bottle.cached_download, pour: true) }
        .to output(/Removing corrupt cached download/).to_stderr
      expect(extractions).to eq(1)
    end

    it "raises without extracting when the refetched download also fails verification", :aggregate_failures do
      expected_checksum = Checksum.new(Digest::SHA256.hexdigest("valid"))
      bottle = cached_bottle(expected_checksum.hexdigest, "mismatched")
      expect(UnpackStrategy).not_to receive(:detect)
      expect(bottle).to receive(:fetch) do
        bottle.cached_download.write("still mismatched")
        raise ChecksumMismatchError.new(bottle.cached_download, expected_checksum,
                                        Checksum.new(Digest::SHA256.hexdigest("still mismatched")))
      end

      expect do
        expect { bottle.stage_from_download_queue(bottle.cached_download, pour: true) }
          .to raise_error(ChecksumMismatchError)
      end.to output(/Removing corrupt cached download/).to_stderr
    ensure
      bottle&.clear_cache
    end

    it "keeps the cached bottle and cleans up when extraction runs out of space", :aggregate_failures do
      content = (TEST_FIXTURE_DIR/"tarballs/testball-0.1.tbz").binread
      bottle = cached_bottle(Digest::SHA256.hexdigest(content), content)
      error = ErrorDuringExecution.new(["tar"], status: 2,
                                                output: [[:stderr, "file: Write failed: No space left on device\n"]])
      allow(UnpackStrategy).to receive(:detect) do |path, **options|
        UnpackStrategy::Tar.new(path, temporary_directory: options.fetch(:temporary_directory)).tap do |strategy|
          allow(strategy).to receive(:system_command!).and_raise(error)
        end
      end
      expect(bottle).not_to receive(:fetch)

      expect { bottle.stage_from_download_queue(bottle.cached_download, pour: true) }
        .to raise_error(ExtractionDiskSpaceError)
      expect(bottle.cached_download.binread).to eq(content)
      expect(HOMEBREW_TEMP_CELLAR.children).to be_empty
    end

    it "keeps a cached bottle matching its checksum that fails to extract", :aggregate_failures do
      content = "valid but unextractable"
      bottle = cached_bottle(Digest::SHA256.hexdigest(content), content)
      allow(UnpackStrategy).to receive(:detect).and_raise("gzip decompression failed")

      expect(bottle).not_to receive(:fetch)

      expect { bottle.stage_from_download_queue(bottle.cached_download, pour: true) }
        .to raise_error(RuntimeError, "gzip decompression failed")
      expect(bottle.cached_download).to exist
    end
  end

  describe "#github_packages_manifest_resource" do
    sig { returns(String) }
    def bottle_domain = "https://mirror.example.com/homebrew-bottles"

    sig { returns(String) }
    def manifest_sha256 = "c847599789efade500c448e8b302fc9a3f985e1e4370e91b339b839b2205d984"

    sig {
      params(root_url: String, manifest_sha256: T.nilable(String), bottle_manifest_sha256: T.nilable(String))
        .returns(Bottle)
    }
    def test_bottle(root_url = bottle_domain, manifest_sha256: nil, bottle_manifest_sha256: nil)
      bottle_spec = BottleSpecification.new
      bottle_spec.root_url(root_url)
      bottle_spec.manifest_sha256(manifest_sha256)
      bottle_spec.sha256({
        cellar:            :any_skip_relocation,
        manifest_sha256:   bottle_manifest_sha256,
        Utils::Bottles.tag.to_sym => "d7b9f4e8bf83608b71fe958a99f19f2e5e68bb2582965d32e41759c24f1aef97",
      }.compact)
      described_class.new(nil, bottle_spec, Utils::Bottles.tag,
                          name: "foo", pkg_version: PkgVersion.new(Version.new("1.2.3"), 0))
    end

    before do
      ENV["HOMEBREW_BOTTLE_DOMAIN"] = bottle_domain
    end

    it "falls back to GHCR for a custom bottle domain" do
      bottle = test_bottle
      manifest_resource = bottle.github_packages_manifest_resource
      downloader = manifest_resource&.downloader
      raise "Expected a GitHub Packages download strategy" unless downloader.is_a?(CurlGitHubPackagesDownloadStrategy)

      expect([manifest_resource&.url, downloader.mirrors]).to eq([
        "#{bottle_domain}/foo/manifests/1.2.3",
        ["#{HOMEBREW_BOTTLE_DEFAULT_DOMAIN}/foo/manifests/1.2.3"],
      ])
    end

    it "fetches a manifest by its digest and expects that checksum when the bottle block has one" do
      manifest_resource = test_bottle(manifest_sha256:).github_packages_manifest_resource

      expect([manifest_resource&.url, manifest_resource&.checksum&.hexdigest]).to eq([
        "#{bottle_domain}/foo/manifests/sha256:#{manifest_sha256}",
        manifest_sha256,
      ])
    end

    it "fetches the bottle's own manifest in place of the index when the bottle has its digest" do
      manifest_resource = test_bottle(manifest_sha256:, bottle_manifest_sha256: TEST_SHA256)
                          .github_packages_manifest_resource

      expect([manifest_resource&.url, manifest_resource&.checksum&.hexdigest, manifest_resource&.specs&.[](:headers)])
        .to eq([
          "#{bottle_domain}/foo/manifests/sha256:#{TEST_SHA256}",
          TEST_SHA256,
          ["Accept: application/vnd.oci.image.manifest.v1+json", "Authorization: #{HOMEBREW_GITHUB_PACKAGES_AUTH}"],
        ])
    end

    it "discards a manifest with the wrong checksum and fetches it once more before failing", :aggregate_failures do
      bottle = test_bottle(manifest_sha256:)
      manifest_resource = bottle.github_packages_manifest_resource
      raise "Expected a bottle manifest resource" if manifest_resource.nil?

      expect(manifest_resource).to receive(:clear_cache).twice
      expect(manifest_resource).to receive(:fetch).twice.and_raise(
        ChecksumMismatchError.new(Pathname("manifest.json"), Checksum.new(manifest_sha256),
                                  Checksum.new(TEST_SHA256)),
      )

      expect { bottle.fetch_tab }.to raise_error(ChecksumMismatchError)
    end

    it "keeps the bottle mirror when neither manifest URL is available", :aggregate_failures do
      bottle = test_bottle
      manifest_resource = bottle.github_packages_manifest_resource
      raise "Expected a bottle manifest resource" if manifest_resource.nil?

      allow(manifest_resource).to receive(:fetch)
        .and_raise(DownloadError.new(manifest_resource, RuntimeError.new("manifest missing")))

      expect { bottle.fetch_tab }.to raise_error(DownloadError)
      expect(bottle.url).to start_with(bottle_domain)
    end

    it "does not create a manifest resource for an unrelated flat bottle domain" do
      bottle = test_bottle("https://example.com/bottles")

      expect(bottle.github_packages_manifest_resource).to be_nil
    end

    it "finds its attestation in the manifest the JSON API names" do
      bottle = test_bottle(manifest_sha256:, bottle_manifest_sha256: TEST_SHA256)

      expect(bottle.github_packages_platform_manifest_resource).to be(bottle.github_packages_manifest_resource)
    end

    it "does not know its own manifest before its index is downloaded" do
      expect(test_bottle(manifest_sha256:).github_packages_platform_manifest_resource).to be_nil
    end

    context "with a downloaded index" do
      sig { returns(Bottle) }
      let(:bottle) { test_bottle }

      sig { returns(T::Hash[String, String]) }
      def index_annotations
        { "org.opencontainers.image.ref.name" => "1.2.3.#{Utils::Bottles.tag}",
          "sh.brew.bottle.digest"             => bottle.resource.checksum.to_s }
      end

      sig { returns(String) }
      def platform_manifest
        JSON.generate("layers" => [], "annotations" => index_annotations.merge("sh.brew.attestation" => "bundle"))
      end

      before do
        index = bottle.github_packages_manifest_resource
        raise "Expected a bottle manifest resource" if index.nil?

        index.cached_download.dirname.mkpath
        index.cached_download.write(JSON.generate("manifests" => [{
          "digest"      => "sha256:#{Digest::SHA256.hexdigest(platform_manifest)}",
          "annotations" => index_annotations,
        }]))
      end

      it "fetches its own manifest by the digest the index lists" do
        manifest_resource = bottle.github_packages_platform_manifest_resource
        digest = Digest::SHA256.hexdigest(platform_manifest)

        expect([manifest_resource&.url, manifest_resource&.checksum&.hexdigest, manifest_resource&.mirrors,
                manifest_resource&.specs&.[](:headers)])
          .to eq([
            "#{bottle_domain}/foo/manifests/sha256:#{digest}",
            digest,
            ["#{HOMEBREW_BOTTLE_DEFAULT_DOMAIN}/foo/manifests/sha256:#{digest}"],
            ["Accept: application/vnd.oci.image.manifest.v1+json", "Authorization: #{HOMEBREW_GITHUB_PACKAGES_AUTH}"],
          ])
      end

      it "caches its own manifest under a different name from the index" do
        expect(bottle.github_packages_platform_manifest_resource&.name)
          .to eq("foo_bottle_manifest--#{Utils::Bottles.tag}")
      end

      it "has no attestation bundle before its own manifest is downloaded" do
        expect(bottle.attestation_bundle).to be_nil
      end

      it "reads the attestation bundle from its own manifest" do
        bottle.github_packages_platform_manifest_resource&.cached_download&.write(platform_manifest)

        expect(bottle.attestation_bundle).to eq("bundle")
      end

      it "refuses its own manifest if that is not the one the index lists" do
        bottle.github_packages_platform_manifest_resource&.cached_download&.write("#{platform_manifest}\n")

        expect { bottle.attestation_bundle }.to raise_error(ChecksumMismatchError)
      end

      it "rejects an index that does not list the bottle" do
        bottle.github_packages_manifest_resource&.cached_download&.write(JSON.generate("manifests" => [{
          "digest"      => "sha256:#{TEST_SHA256}",
          "annotations" => index_annotations.merge("org.opencontainers.image.ref.name" => "1.2.3.other"),
        }]))

        expect { bottle.github_packages_platform_manifest_resource }
          .to raise_error(Resource::BottleManifest::Error, /matching bottle checksum/)
      end
    end
  end

  describe "#sbom_supplement" do
    it "reads the supplement from a valid bottle manifest" do
      bottle_spec = BottleSpecification.new
      bottle_spec.sha256(arm64_big_sur: "deadbeef" * 8)
      bottle = described_class.new(nil, bottle_spec, Utils::Bottles::Tag.from_symbol(:arm64_big_sur),
                                   name: "foo", pkg_version: PkgVersion.new(Version.new("1.2.3"), 0))
      supplement = { "packages" => [{ "SPDXID" => "SPDXRef-Compiler" }] }
      manifest_resource = instance_double(
        Resource::BottleManifest,
        downloaded_and_valid?: true,
        sbom_supplement:       supplement,
      )

      allow(bottle).to receive(:github_packages_manifest_resource).and_return(manifest_resource)

      expect(bottle.sbom_supplement).to eq(supplement)
    end
  end
end
