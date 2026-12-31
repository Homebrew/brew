# typed: true
# frozen_string_literal: true

require "resource"
require "bottle"
require "github_packages"
require "livecheck"

RSpec.describe Resource do
  sig { returns(Resource) }
  subject(:resource) { described_class.new("test") }

  def temporary_path
    downloader = resource.downloader
    raise "Expected a curl download strategy" unless downloader.is_a?(CurlDownloadStrategy)

    downloader.temporary_path
  end

  let(:livecheck_resource) do
    described_class.new do
      url "https://brew.sh/foo-1.0.tar.gz"
      sha256 "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

      livecheck do
        url "https://brew.sh/test/releases"
        regex(/foo[._-]v?\d+(?:\.\d+)+\.t/i)
      end
    end
  end

  describe "#url" do
    it "sets the URL" do
      resource.url("foo")
      expect(resource.url).to eq("foo")
    end

    it "can set the URL with specifications" do
      resource.url("foo", branch: "master")
      expect(resource).to have_attributes(url: "foo", specs: eq({ branch: "master" }))
    end

    it "can set the URL with a custom download strategy class" do
      strategy = Class.new(AbstractDownloadStrategy)
      resource.url("foo", using: strategy)
      expect(resource).to have_attributes(url: "foo", download_strategy: eq(strategy))
    end

    it "can set the URL with specifications and a custom download strategy class" do
      strategy = Class.new(AbstractDownloadStrategy)
      resource.url("foo", using: strategy, branch: "master")
      expect(resource).to have_attributes(url: "foo", specs: eq({ branch: "master" }),
                                          download_strategy: eq(strategy))
    end

    it "can set the URL with a custom download strategy symbol" do
      resource.url("foo", using: :git)
      expect(resource).to have_attributes(url: "foo", download_strategy: eq(GitDownloadStrategy))
    end

    it "raises an error if the download strategy class is unknown" do
      expect { resource.url("foo", using: Class.new) }.to raise_error(TypeError)
    end

    it "does not mutate the specifications hash", :aggregate_failures do
      specs = { using: :git, branch: "master" }
      resource.url("foo", **specs)
      expect(resource.specs).to eq(branch: "master")
      expect(resource.using).to eq(:git)
      expect(specs).to eq(using: :git, branch: "master")
    end
  end

  describe "#livecheck" do
    it "returns the configured livecheck from a resource block" do
      expect(resource.livecheck { skip "archived" }).to equal(resource.livecheck)
    end

    specify "when `livecheck` block is set" do
      expect(livecheck_resource.livecheck).to have_attributes(
        url:   "https://brew.sh/test/releases",
        regex: eq(/foo[._-]v?\d+(?:\.\d+)+\.t/i),
      )
    end
  end

  describe "#livecheck_defined?" do
    specify do
      expect([resource.livecheck_defined?, livecheck_resource.livecheck_defined?]).to match([be(false), be(true)])
    end
  end

  describe "#version" do
    it "sets the version", :aggregate_failures do
      resource.version("1.0")
      expect(resource.version).to eq(Version.parse("1.0"))
      expect(resource.version).not_to be_detected_from_url
    end

    it "can detect the version from a URL" do
      resource.url("https://brew.sh/foo-1.0.tar.gz")
      expect(resource.version).to eq(Version.parse("1.0")).and be_detected_from_url
    end

    it "can set the version with a scheme" do
      klass = Class.new(Version)
      resource.version klass.new("1.0")
      expect(resource.version).to eq(Version.parse("1.0")).and be_a(klass)
    end

    it "can set the version from a tag" do
      resource.url("https://brew.sh/foo-1.0.tar.gz", tag: "v1.0.2")
      expect(resource.version).to eq(Version.parse("1.0.2")).and be_detected_from_url
    end

    it "returns nil if unset" do
      expect(resource.version).to be_nil
    end
  end

  describe "#mirrors" do
    it "is empty by defaults" do
      expect(resource.mirrors).to be_empty
    end

    it "returns an array of mirrors added with #mirror" do
      resource.mirror("foo")
      resource.mirror("bar")
      expect(resource.mirrors).to eq(%w[foo bar])
    end
  end

  describe "#downloader" do
    def download_urls
      downloader = resource.downloader
      raise "Expected a curl download strategy" unless downloader.is_a?(CurlDownloadStrategy)

      [downloader.url, *downloader.mirrors]
    end

    before do
      %w[
        HOMEBREW_ARTIFACT_DOMAIN
        HOMEBREW_ARTIFACT_DOMAIN_NO_FALLBACK
        HOMEBREW_BOTTLE_DOMAIN
        HOMEBREW_PIP_INDEX_URL
      ].each { |variable| ENV.delete(variable) }
    end

    context "with a glibc-bootstrap release" do
      let(:url) { "https://github.com/Homebrew/glibc-bootstrap/releases/download/1.0.0/bootstrap-binutils.tar.gz" }

      before { resource.url(url) }

      it "tries the artifact domain before GitHub" do
        ENV["HOMEBREW_ARTIFACT_DOMAIN"] = "https://artifacts.example.com"

        expect(download_urls).to eq([url.sub("https://github.com", "https://artifacts.example.com"), url])
      end

      it "only uses the artifact domain when falling back is disabled" do
        ENV["HOMEBREW_ARTIFACT_DOMAIN"] = "https://artifacts.example.com"
        ENV["HOMEBREW_ARTIFACT_DOMAIN_NO_FALLBACK"] = "1"

        expect(download_urls).to eq([url.sub("https://github.com", "https://artifacts.example.com")])
      end

      it "tries a custom bottle domain before GitHub" do
        ENV["HOMEBREW_BOTTLE_DOMAIN"] = "https://bottles.example.com"

        expect(download_urls)
          .to eq(["https://bottles.example.com/glibc-bootstrap/1.0.0/bootstrap-binutils.tar.gz", url])
      end
    end

    it "tries the configured pip index before PyPI" do
      url = "https://files.pythonhosted.org/packages/ab/cd/foo-1.0.tar.gz"
      ENV["HOMEBREW_PIP_INDEX_URL"] = "https://pypi.example.com/simple/"
      resource.url(url)

      expect(download_urls).to eq(["https://pypi.example.com/packages/ab/cd/foo-1.0.tar.gz", url])
    end
  end

  describe "#files" do
    it "pairs the resource with the files to install from it" do
      expect(resource.files("bin/foo", "share")).to have_attributes(resource:, files: ["bin/foo", "share"])
    end
  end

  describe "#prepare_patches" do
    let(:f) do
      formula do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0.tar.gz"
        resource "bar" do
          url "bar-1.0.tar.gz"
          patch :DATA
        end
      end
    end

    it "points embedded patches at the file of the formula that owns the resource" do
      embedded_patch = f.resource("bar").patches.fetch(0)
      raise "Expected an embedded patch" unless embedded_patch.is_a?(DATAPatch)

      f.resource("bar").prepare_patches

      expect(embedded_patch.path).to eq(f.path)
    end
  end

  describe Resource::Local do
    it "is named after the local file and uses it without downloading", :aggregate_failures do
      path = "#{mktmpdir}/testball--0.1.all.bottle.tar.gz"
      local_resource = described_class.new(path)

      expect(local_resource.name).to eq("testball--0.1.all.bottle.tar.gz")
      expect(local_resource.cached_download).to eq(Pathname(path))
    end
  end

  describe Resource::Patch do
    it "is queued for download under the last component of its URL" do
      patch_resource = described_class.new { url "https://brew.sh/patches/fix.diff" }

      expect(patch_resource.download_queue_name).to eq("fix.diff")
    end

    it "is queued for download under its name when it has no URL" do
      expect(described_class.new.download_queue_name).to eq("patch")
    end
  end

  describe "#checksum" do
    it "returns nil if unset" do
      expect(resource.checksum).to be_nil
    end

    it "returns the checksum set with #sha256" do
      resource.sha256(TEST_SHA256)
      expect(resource.checksum).to eq(Checksum.new(TEST_SHA256))
    end
  end

  describe "#download_strategy" do
    it "returns the download strategy", :aggregate_failures do
      strategy = Class.new(AbstractDownloadStrategy)
      expect(DownloadStrategyDetector)
        .to receive(:detect).with("foo", nil).and_return(strategy)
      resource.url("foo")
      expect(resource.download_strategy).to eq(strategy)
    end
  end

  describe "#fetch" do
    let(:url) do
      ENV["HOMEBREW_PRIVATE_TOKEN"] = "glpat-secret"
      ENV.clear_sensitive_environment_for_eval! do
        "https://example.com/foo.tar.gz?private_token=#{ENV.fetch("HOMEBREW_PRIVATE_TOKEN", nil)}"
      end
    end
    let(:headers) do
      {
        "accept-ranges"  => "bytes",
        "content-length" => "37182",
      }
    end

    before do
      resource.url(url)
      allow(resource.downloader).to receive(:curl_version).and_return(Version.new("8.15.0"))
      allow(resource.downloader).to receive(:curl_headers).with(any_args)
                                                          .and_return({ responses: [{ headers: }] })
    end

    after do
      ENV.delete("HOMEBREW_PRIVATE_TOKEN")
      resource.clear_cache
    end

    context "when a redirect drops the authorisation header" do
      before do
        resource.url("https://example.com/archive-1.0.tar.gz", headers: ["Authorization: fixture"])
        strategy = resource.downloader
        allow(strategy).to receive(:resolve_url_basename_time_file_size)
          .and_return(["https://example.com/file.tar.gz", "file.tar.gz", nil, 0, nil, true])
        temporary_path.dirname.mkpath
        allow(strategy).to receive(:_fetch) { temporary_path.write("archive") }
      end

      it "keeps the queued resource reachable" do
        queued = { resource => :queued }

        resource.fetch(verify_download_integrity: false)

        expect(queued.fetch(resource)).to eq(:queued)
      end
    end

    context "with deferred environment placeholders" do
      let(:command_call) do
        receive(:system_command)
          .with(
            /curl/,
            hash_including(args: array_including("https://example.com/foo.tar.gz?private_token=glpat-secret")),
          )
          .at_least(:once)
          .and_return(instance_double(SystemCommand::Result, success?: true, stdout: "", assert_success!: nil))
      end

      it "expands them while downloading", :aggregate_failures do
        expect(url).to include(EnvSensitive::DEFERRED_PLACEHOLDER_PREFIX)
        expect(resource.downloader).to command_call

        temporary_path.dirname.mkpath
        FileUtils.touch temporary_path
        resource.fetch(verify_download_integrity: false)
      end
    end

    context "with a custom download strategy" do
      before do
        resource.url(url, using: Class.new(CurlDownloadStrategy))
        allow(resource.downloader).to receive(:curl_version).and_return(Version.new("8.15.0"))
        allow(resource.downloader).to receive(:curl_headers).with(any_args).and_return({ responses: [{ headers: }] })
        temporary_path.dirname.mkpath
        FileUtils.touch temporary_path
      end

      let(:request) { hash_including(args: array_including(url)) }
      let(:response) { instance_double(SystemCommand::Result, success?: true, stdout: "", assert_success!: nil) }

      it "does not expand placeholders for custom curl download strategies", :aggregate_failures do
        expect(url).to include(EnvSensitive::DEFERRED_PLACEHOLDER_PREFIX)
        expect(resource.downloader).to receive(:system_command).with(/curl/, request)
                                                               .at_least(:once)
                                                               .and_return(response)
        resource.fetch(verify_download_integrity: false)
      end
    end
  end

  describe "#stage" do
    let(:last_modified) { Time.utc(2026, 5, 6, 13, 43, 5) }
    let(:tarball) { TEST_FIXTURE_DIR/"tarballs/testball-0.1.tbz" }
    let(:url) { "https://files.pythonhosted.org/packages/ab/cd/efg/testball-0.1.tbz" }

    before do
      resource.url(url)
      resource.sha256(tarball.sha256)
      allow(resource.downloader).to receive(:resolve_url_basename_time_file_size)
        .and_return([url, tarball.basename.to_s, last_modified, tarball.size, "application/x-bzip2", false])
      allow(resource.downloader).to receive(:_fetch) do
        temporary_path.dirname.mkpath
        FileUtils.cp tarball, temporary_path
        FileUtils.touch temporary_path, mtime: last_modified
      end
    end

    after { resource.clear_cache }

    it "records the PyPI last modified time when staged files are older" do
      resource.stage(mktmpdir)

      expect(resource.source_modified_time).to eq(last_modified)
    end

    it "refuses to unpack a cached download that does not match the checksum and removes it", :aggregate_failures do
      resource.sha256("bad0" * 16)
      resource.cached_download.dirname.mkpath
      FileUtils.cp tarball, resource.cached_download

      expect { resource.stage(mktmpdir) }.to raise_error(ChecksumMismatchError)
      # The known-bad download must be removed so the next attempt fetches
      # a fresh copy instead of failing on the same file again.
      expect(resource.cached_download).not_to exist
    end

    it "stages a cached download that matches its checksum" do
      resource.downloader.fetch

      expect { resource.stage(mktmpdir) }.not_to raise_error
    end

    it "rejects a cached official formula resource without a checksum" do
      ENV.delete("HOMEBREW_NO_INSTALL_FROM_API")
      f = formula(url: "foo-1.0.tar.gz")
      allow(f).to receive(:tap).and_return(CoreTap.instance)
      resource.owner = f
      resource.checksum = nil
      resource.downloader.fetch

      expect { resource.stage(mktmpdir) }.to raise_error(ChecksumMissingError)
    end

    it "keeps the recorded modification time out of a staged git checkout's status" do
      staging_path = mktmpdir
      (staging_path/".git").mkpath
      exclude = ""

      resource.stage(staging_path:) { exclude = (staging_path/".git/info/exclude").read }

      expect(exclude).to include(".source_modified_time")
    end

    it "does not verify the cached download when reusing an existing staging directory" do
      resource.downloader.fetch

      mktmpdir do |staging_path|
        (staging_path/"source").mkpath
        (staging_path/".source_modified_time").write(last_modified.to_i.to_s)
        expect(resource).not_to receive(:verify_download_integrity)

        resource.stage(staging_path:, staged: true) { nil }
      end
    end
  end

  describe "#name" do
    subject(:unnamed_resource) { described_class.new }

    it "uses the owner's name when it has none of its own" do
      unnamed_resource.owner = resource
      expect(unnamed_resource.name).to eq("test")
    end

    it "raises an error when the owner has no name either" do
      expect { unnamed_resource.name }.to raise_error("Resource name and owner name are both nil")
    end
  end

  describe "#owner" do
    let(:owner) { described_class.new("test-owner") }

    it "sets the owner" do
      resource.owner = owner
      expect(resource.owner).to eq(owner)
    end

    it "sets its owner to be the patches' owner" do
      resource.patch(:p1) do
        T.bind(self, Resource::Patch)
        url "file:///my.patch"
      end
      resource.owner = owner
      expect(resource.patches).to all(have_attributes(resource: have_attributes(owner:)))
    end
  end

  describe "#patch" do
    it "adds a patch" do
      resource.patch(:p1, :DATA)
      expect([resource.patches.count, resource.patches.first&.strip]).to eq([1, :p1])
    end
  end

  describe Resource::BottleManifest do
    describe "#sbom_supplement" do
      let!(:manifest) do
        bottle_resource = Resource.new("testball")
        bottle_resource.version("1.0")
        bottle_resource.sha256(TEST_SHA256)

        bottle = instance_double(
          Bottle,
          name:     "testball",
          rebuild:  0,
          resource: bottle_resource,
          tag:      Utils::Bottles.tag(:all),
        )
        described_class.new(bottle)
      end

      let(:current_tag_supplement) { { "packages" => [{ "SPDXID" => "SPDXRef-current" }] } }

      it "returns the current platform supplement from an all bottle manifest" do
        manifest_json = {
          "manifests" => [
            {
              "annotations" => {
                "org.opencontainers.image.ref.name" => "1.0.all",
                "sh.brew.bottle.digest"             => TEST_SHA256,
                "sh.brew.sbom.supplement"           => {
                  "tags" => {
                    Utils::Bottles.tag.to_s => current_tag_supplement,
                    "other"                 => { "packages" => [{ "SPDXID" => "SPDXRef-other" }] },
                  },
                }.to_json,
              },
            },
          ],
        }
        cached_download = mktmpdir/"manifest.json"
        cached_download.write(JSON.generate(manifest_json))
        allow(manifest).to receive(:cached_download).and_return(cached_download)

        expect(manifest.sbom_supplement).to eq(current_tag_supplement)
      end
    end

    context "with a cached manifest" do
      subject(:manifest) do
        bottle_resource = Resource.new("testball")
        bottle_resource.version("1.0")
        bottle_resource.sha256(TEST_SHA256)

        described_class.new(instance_double(Bottle, name: "testball", rebuild: 0, resource: bottle_resource,
                                                    tag: Utils::Bottles.tag(:all)))
      end

      let(:cached_download) do
        (mktmpdir/"manifest.json").tap do |path|
          path.write(JSON.generate("manifests" => [{ "annotations" => {
            "org.opencontainers.image.ref.name" => "1.0.all",
            "sh.brew.bottle.digest"             => TEST_SHA256,
            "sh.brew.tab"                       => "{}",
          } }]))
        end
      end

      before do
        allow(manifest).to receive_messages(cached_download:, clear_cache: nil)
      end

      it "accepts a manifest matching its expected digest" do
        manifest.sha256(cached_download.sha256)

        expect { manifest.verify_download_integrity(cached_download) }.not_to raise_error
      end

      it "rejects a manifest that does not match its expected digest" do
        manifest.sha256(TEST_SHA256)

        expect { manifest.verify_download_integrity(cached_download) }.to raise_error(ChecksumMismatchError)
      end

      it "only parses a manifest that has no expected digest" do
        expect { manifest.verify_download_integrity(cached_download) }.not_to raise_error
      end

      it "lists each bottle's own manifest digest in an index" do
        cached_download.write(JSON.generate("manifests" => %w[arm64_sequoia arm64_sonoma].map do |tag|
          {
            "digest"      => "sha256:#{Digest::SHA256.hexdigest(tag)}",
            "annotations" => { "org.opencontainers.image.ref.name" => "1.0.#{tag}",
                               "sh.brew.bottle.digest"             => TEST_SHA256 },
          }
        end))

        # Bottles for several tags can share a checksum.
        expect(manifest.platform_manifest_sha256s).to eq(
          ["1.0.arm64_sequoia", TEST_SHA256] => Digest::SHA256.hexdigest("arm64_sequoia"),
          ["1.0.arm64_sonoma", TEST_SHA256]  => Digest::SHA256.hexdigest("arm64_sonoma"),
        )
      end

      it "refuses to list digests from an index that does not match its expected digest" do
        manifest.sha256(TEST_SHA256)

        expect { manifest.platform_manifest_sha256s }.to raise_error(ChecksumMismatchError)
      end

      it "checks the same bytes of an index that it lists digests from" do
        manifest.sha256(cached_download.sha256)
        allow(cached_download).to receive(:read).and_return(JSON.generate("manifests" => []))

        expect { manifest.platform_manifest_sha256s }.to raise_error(ChecksumMismatchError)
      end

      it "reads the tab from a bottle's own manifest" do
        cached_download.write(JSON.generate("layers" => [], "annotations" => {
          "org.opencontainers.image.ref.name" => "1.0.all",
          "sh.brew.bottle.digest"             => TEST_SHA256,
          "sh.brew.tab"                       => '{"compiler":"clang"}',
        }))

        expect(manifest.tab).to eq("compiler" => "clang")
      end

      it "reads the attestation bundle from a bottle's own manifest" do
        cached_download.write(JSON.generate("layers" => [], "annotations" => {
          "org.opencontainers.image.ref.name" => "1.0.all",
          "sh.brew.bottle.digest"             => TEST_SHA256,
          "sh.brew.attestation"               => '{"mediaType":"bundle"}',
        }))

        expect(manifest.attestation_bundle).to eq('{"mediaType":"bundle"}')
      end

      it "has no attestation bundle, sizes or executables in a manifest published without them" do
        expect(manifest)
          .to have_attributes(attestation_bundle: nil, bottle_size: nil, installed_size: nil, path_exec_files: nil)
      end

      it "rejects another bottle's own manifest" do
        cached_download.write(JSON.generate("layers" => [], "annotations" => {
          "org.opencontainers.image.ref.name" => "1.0.all",
          "sh.brew.bottle.digest"             => "faceb00c" * 8,
          "sh.brew.tab"                       => "{}",
        }))

        expect { manifest.tab }.to raise_error(Resource::BottleManifest::Error, /matching bottle checksum/)
      end

      it "discards a cached manifest that does not match its expected digest", :aggregate_failures do
        manifest.sha256(TEST_SHA256)

        expect(manifest).to receive(:clear_cache)
        expect(manifest.downloaded_and_valid?).to be(false)
      end

      it "refuses to read a cached manifest that does not match its expected digest" do
        manifest.sha256(TEST_SHA256)

        expect { manifest.tab }.to raise_error(ChecksumMismatchError)
      end

      it "checks the same bytes of a cached manifest that it parses" do
        manifest.sha256(cached_download.sha256)
        allow(cached_download).to receive(:read).and_return(cached_download.read.sub('"{}"', '"[]"'))

        expect { manifest.tab }.to raise_error(ChecksumMismatchError)
      end

      def write_annotations(annotations)
        cached_download.write(JSON.generate("manifests" => [{ "annotations" => {
          "org.opencontainers.image.ref.name" => "1.0.all",
          "sh.brew.bottle.digest"             => TEST_SHA256,
        }.merge(annotations) }]))
      end

      it "reads the bottle's sizes and executables from the manifest" do
        write_annotations(
          "sh.brew.bottle.size"           => "1024",
          "sh.brew.bottle.installed_size" => "4096",
          "sh.brew.path_exec_files"       => "bin/foo,sbin/bar",
        )

        expect(manifest)
          .to have_attributes(bottle_size: 1024, installed_size: 4096, path_exec_files: ["bin/foo", "sbin/bar"])
      end

      it "rejects a tab that is not valid JSON" do
        write_annotations("sh.brew.tab" => "{")

        expect { manifest.tab }.to raise_error(Resource::BottleManifest::Error, "Couldn't parse tab JSON.")
      end

      it "rejects a manifest that is not valid JSON" do
        cached_download.write("{")

        expect { manifest.tab }
          .to raise_error(Resource::BottleManifest::Error, /corrupted or modified \(it is not valid JSON\)/)
      end

      it "returns an SBOM supplement that is not split by platform" do
        write_annotations("sh.brew.sbom.supplement" => { "packages" => [{ "SPDXID" => "SPDXRef-all" }] }.to_json)

        expect(manifest.sbom_supplement).to eq("packages" => [{ "SPDXID" => "SPDXRef-all" }])
      end

      it "has no SBOM supplement when none is published for this platform" do
        write_annotations("sh.brew.sbom.supplement" => { "tags" => { "other" => { "packages" => [] } } }.to_json)

        expect(manifest.sbom_supplement).to be_nil
      end

      it "ignores an SBOM supplement that is not valid JSON" do
        write_annotations("sh.brew.sbom.supplement" => "{")

        expect(manifest.sbom_supplement).to be_nil
      end
    end
  end

  describe "#verify_download_integrity" do
    let(:fn) { mktmpdir/"test.tar.gz" }

    let(:other_resource) { described_class.new("other") }

    before do
      fn.write "content"
      digest = Digest::SHA256.hexdigest("content")
      resource.sha256(digest)

      other_resource.sha256(digest)
    end

    specify "skips files already verified in this process" do
      expect(fn).to receive(:sha256).once.and_call_original

      resource.verify_download_integrity(fn)
      other_resource.verify_download_integrity(fn)
    end
  end

  specify "#verify_download_integrity_missing", :aggregate_failures do
    fn = Pathname.new("test")

    allow(fn).to receive(:file?).and_return(true)
    expect(fn).to receive(:sha256).and_return(Digest::SHA256.hexdigest("content"))

    expect { resource.verify_download_integrity(fn) }.to output(/Cannot verify integrity/).to_stderr
  end

  describe "official formula checksums" do
    let(:f) do
      formula do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0.tar.gz"
        resource "bar" do
          url "bar-1.0.tar.gz"
        end
        patch do
          url "https://brew.sh/foo.diff"
        end
        head do
          url "https://brew.sh/foo.tar.gz"
          resource "moving" do
            url "https://brew.sh/latest.tar.gz"
          end
          resource "versioned" do
            url "https://brew.sh/versioned-1.0.tar.gz"
          end
        end
      end
    end
    let(:download) { mktmpdir/"source.tar.gz" }

    before do
      ENV.delete("HOMEBREW_NO_INSTALL_FROM_API")
      allow(f).to receive(:tap).and_return(CoreTap.instance)
      download.write("content")
    end

    it "rejects a stable source archive without a checksum" do
      expect { f.active_spec.verify_download_integrity(download) }.to raise_error(ChecksumMissingError)
    end

    it "rejects a resource without a checksum" do
      expect { f.resource("bar").verify_download_integrity(download) }.to raise_error(ChecksumMissingError)
    end

    it "rejects a resource of another resource without a checksum" do
      nested = described_class.new
      nested.url("https://brew.sh/baz-1.0.tar.gz")
      nested.owner = f.resource("bar")

      expect { nested.verify_download_integrity(download) }.to raise_error(ChecksumMissingError)
    end

    it "rejects a cached external patch without a checksum" do
      patch = f.patchlist.fetch(0)
      raise "Expected an external patch" unless patch.is_a?(ExternalPatch)

      allow(patch).to receive_messages(downloaded?: true, cached_download: download)
      allow(patch.resource).to receive(:unpack)

      expect { patch.apply }.to raise_error(ChecksumMissingError)
    end

    it "keeps the development override for missing checksums" do
      ENV["HOMEBREW_NO_INSTALL_FROM_API"] = "1"

      expect { f.active_spec.verify_download_integrity(download) }.to output(/Cannot verify integrity/).to_stderr
    end

    it "still rejects mismatches with the development override" do
      ENV["HOMEBREW_NO_INSTALL_FROM_API"] = "1"
      f.resource("bar").sha256(TEST_SHA256)

      expect { f.resource("bar").verify_download_integrity(download) }.to raise_error(ChecksumMismatchError)
    end

    it "warns for third-party formulae until the next major release" do
      allow(f).to receive(:tap).and_return(Tap.fetch("test/tap"))

      expect { f.active_spec.verify_download_integrity(download) }.to output(/Cannot verify integrity/).to_stderr
    end

    it "allows the moving HEAD source archive" do
      expect { f.head&.resource&.verify_download_integrity(download) }.to output(/Cannot verify integrity/).to_stderr
    end

    it "allows a moving HEAD resource archive" do
      expect { f.head&.resource("moving")&.verify_download_integrity(download) }
        .to output(/Cannot verify integrity/).to_stderr
    end

    it "rejects a versioned HEAD resource archive without a checksum" do
      expect do
        f.head&.resource("versioned")&.verify_download_integrity(download)
      end.to raise_error(ChecksumMissingError)
    end

    it "still rejects mismatches for moving HEAD resources" do
      f.head&.resource("moving")&.sha256(TEST_SHA256)

      expect { f.head&.resource("moving")&.verify_download_integrity(download) }.to raise_error(ChecksumMismatchError)
    end

    it "requires checksums for stable resources with a HEAD version" do
      f.resource("bar").version("HEAD")

      expect { f.resource("bar").verify_download_integrity(download) }.to raise_error(ChecksumMissingError)
    end
  end

  specify "#verify_download_integrity_mismatch" do
    fn = Pathname.new("foo")
    allow(fn).to receive_messages(file?: true, sha256: Digest::SHA256.hexdigest("mismatch"))
    resource.sha256(TEST_SHA256)

    expect { resource.verify_download_integrity(fn) }.to raise_error(ChecksumMismatchError)
  end
end
