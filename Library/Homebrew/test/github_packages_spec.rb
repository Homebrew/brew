# typed: true
# frozen_string_literal: true

require "attestation"
require "github_packages"

RSpec.describe GitHubPackages do
  def skopeo_result(success: true, stdout: "", stderr: "")
    status = instance_double(Process::Status, success?: success, exitstatus: success ? 0 : 1)
    SystemCommand::Result.new(["skopeo"], [[:stdout, stdout], [:stderr, stderr]], status, secrets: [])
  end

  describe ".image_version_rebuild" do
    it "rejects a version containing a line feed" do
      expect { described_class.image_version_rebuild("marker\n1.0") }.to raise_error(ArgumentError)
    end

    it "rejects a version ending with a line feed" do
      expect { described_class.image_version_rebuild("1.0\n") }.to raise_error(ArgumentError)
    end
  end

  describe ".downloads" do
    before do
      allow(Time).to receive(:now).and_return(Time.utc(2026, 10, 23, 12))
      allow(Utils::Curl).to receive(:curl_output).and_return(
        instance_double(SystemCommand::Result, success?: true, stdout: <<~HTML),
          <span>Total downloads</span><h3 title="22776486">22.8M</h3>
          <div aria-label="Downloads for the last 30 days"><svg>
            <rect data-merge-count="1234" data-date="2026-10-23"></rect>
            <rect data-date="2026-10-22" data-merge-count="2345"></rect>
          </svg></div>
        HTML
      )
    end

    it "reads exact package totals instead of rounded totals or recent tags" do
      expect(described_class.downloads("wget")&.serialize).to include(
        "all_time" => 22_776_486, "last_30_days" => 3579,
        "start_date" => "2026-10-22", "end_date" => "2026-10-23",
        "fetched_at" => "2026-10-23T12:00:00Z"
      )
    end

    it "reuses a successful snapshot on the same UTC day" do
      described_class.downloads("wget")
      expect(Utils::Curl).not_to receive(:curl_output)

      described_class.downloads("wget")
    end

    it "refreshes a snapshot on the next UTC day" do
      described_class.downloads("wget")
      allow(Time).to receive(:now).and_return(Time.utc(2026, 10, 24))
      expect(Utils::Curl).to receive(:curl_output).once

      described_class.downloads("wget")
    end

    it "replaces a cached snapshot that cannot be parsed" do
      write_test_file(HOMEBREW_CACHE/"github-packages-downloads/wget.json", "not JSON")

      expect(described_class.downloads("wget")&.all_time).to eq(22_776_486)
    end

    it "does not interpret missing chart data as zero downloads" do
      allow(Utils::Curl).to receive(:curl_output).and_return(
        instance_double(SystemCommand::Result, success?: true, stdout: '<h3 title="100">100</h3>'),
      )

      expect(described_class.downloads("wget")).to be_nil
    end
  end

  describe "#upload_bottles" do
    test_each_hash(
      %w[foo bar]     => ["Uploaded foo", "Uploaded bar"],
      %w[foo bar baz] => [
        "Uploaded foo",
        "Upload progress: 1 formula(e) uploaded, 2 remaining",
        "Uploaded bar",
        "Upload progress: 2 formula(e) uploaded, 1 remaining",
        "Uploaded baz",
        "Upload progress: 3 formula(e) uploaded, 0 remaining",
      ],
    ) do |formula_names, expected_events|
      context "with GitHub Packages credentials" do
        let(:github_packages) { described_class.new }

        let(:events) { [] }

        before do
          allow(Homebrew::EnvConfig).to receive_messages(
            github_packages_user:  "brewtest",
            github_packages_token: "ghp_test",
          )

          allow(github_packages).to receive(:load_schemas!)
          allow(Utils::Executable).to receive(:ensure!).and_return(Pathname("skopeo"))
          allow(github_packages).to receive(:build_image) do |_, _, _, formula_full_name|
            GitHubPackages::Image.new(root: Pathname(formula_full_name), uri: formula_full_name, package_url: "",
                                      index_sha256: "")
          end
          allow(github_packages).to receive(:preupload_check).and_return(["foo", nil])
          allow(github_packages).to receive(:upload_image) { |_, _, _, image| events << "Uploaded #{image.uri}" }
          allow(github_packages).to receive(:ohai) { |message| events << message }
        end

        it "reports the expected progress when uploading #{formula_names.length} bottles" do
          github_packages.upload_bottles(formula_names.to_h { |name| [name, {}] },
                                         keep_old: false, dry_run: false, warn_on_error: false)

          expect(events).to eq(expected_events)
        end
      end
    end

    it "gives each image index digest to the block before uploading anything" do
      github_packages = described_class.new
      events = []

      allow(Homebrew::EnvConfig).to receive_messages(
        github_packages_user:  "brewtest",
        github_packages_token: "ghp_test",
      )
      allow(github_packages).to receive(:load_schemas!)
      allow(Utils::Executable).to receive(:ensure!).and_return(Pathname("skopeo"))
      allow(github_packages).to receive_messages(
        build_image:     GitHubPackages::Image.new(root: Pathname("foo"), uri: "foo", package_url: "",
                                                   index_sha256: "index-sha256"),
        preupload_check: ["foo", nil],
      )
      allow(github_packages).to receive(:upload_image) { events << "Uploaded" }

      github_packages.upload_bottles({ "foo" => {} }, keep_old: false, dry_run: false,
                                     warn_on_error: false) { |manifest_sha256s| events << manifest_sha256s }

      expect(events).to eq([{ "foo" => "index-sha256" }, "Uploaded"])
    end

    it "does not replace an image index that changed after `--keep-old` built on it", :aggregate_failures do
      github_packages = described_class.new

      allow(Homebrew::EnvConfig).to receive_messages(
        github_packages_user:  "brewtest",
        github_packages_token: "ghp_test",
      )
      allow(github_packages).to receive(:load_schemas!)
      allow(Utils::Executable).to receive(:ensure!).and_return(Pathname("skopeo"))
      allow(github_packages).to receive_messages(
        build_image:     GitHubPackages::Image.new(root: Pathname("foo"), uri: "foo", package_url: "",
                                                   index_sha256: "", base_index_sha256: "built-on"),
        preupload_check: ["foo", "changed"],
      )
      expect(github_packages).not_to receive(:upload_image)

      expect { github_packages.upload_bottles({ "foo" => {} }, keep_old: true, dry_run: false, warn_on_error: false) }
        .to raise_error(SystemExit).and output(/foo changed/).to_stderr
    end

    it "fails instead of skipping an image it cannot upload once the block pinning it is committed" do
      github_packages = described_class.new

      allow(Homebrew::EnvConfig).to receive_messages(github_packages_user:  "brewtest",
                                                     github_packages_token: "ghp_test")
      allow(Utils::Executable).to receive(:ensure!).and_return(Pathname("skopeo"))
      allow(github_packages).to receive_messages(
        load_schemas!: nil,
        upload_image:  nil,
        build_image:   GitHubPackages::Image.new(root: Pathname("foo"), uri: "foo", package_url: "",
                                                 index_sha256: ""),
      )
      expect(github_packages).to receive(:preupload_check)
        .with(any_args, hash_including(warn_on_error: false))
        .and_return(["foo", nil])

      github_packages.upload_bottles({ "foo" => {} }, keep_old: false, dry_run: false, warn_on_error: true)
    end

    context "when an image is already uploaded, so its upload is skipped" do
      let(:github_packages) { described_class.new }
      let(:index) do
        JSON.generate(manifests: [{ annotations: { "org.opencontainers.image.ref.name" => "1.0.arm64_sonoma",
                                                   "sh.brew.bottle.digest"             => "a" * 64 } }])
      end

      before do
        allow(Homebrew::EnvConfig).to receive_messages(github_packages_user:  "brewtest",
                                                       github_packages_token: "ghp_test")
        allow(Utils::Executable).to receive(:ensure!).and_return(Pathname("skopeo"))
        allow(github_packages).to receive_messages(
          load_schemas!:  nil,
          system_command: instance_double(SystemCommand::Result, stdout: index, stderr: "",
                                          status: instance_double(Process::Status, success?: true)),
        )
      end

      def uploaded_sha256s(tags)
        bottles_hash = { "foo" => { "formula" => { "name" => "foo", "pkg_version" => "1.0" },
                                    "bottle"  => { "root_url" => "https://ghcr.io/v2/homebrew/core", "tags" => tags } } }
        yielded = []
        github_packages.upload_bottles(bottles_hash, keep_old: false, dry_run: false,
                                       warn_on_error: true) { |_, uploaded| yielded << uploaded }
        yielded.fetch(0)
      end

      it "gives the block its image index if that lists every bottle of the bottle block" do
        expect(uploaded_sha256s({ "arm64_sonoma" => { "sha256" => "a" * 64 } }))
          .to eq("foo" => Digest::SHA256.hexdigest(index))
      end

      it "does not give the block an image index that lacks a bottle of the bottle block" do
        expect(uploaded_sha256s({ "arm64_sonoma" => { "sha256" => "a" * 64 },
                                  "arm64_linux"  => { "sha256" => "b" * 64 } })).to eq({})
      end
    end

    it "includes skipped bottles in progress" do
      github_packages = described_class.new
      bottles_hash = {
        "foo" => {},
        "bar" => {},
        "baz" => {},
      }

      allow(Homebrew::EnvConfig).to receive_messages(
        github_packages_user:  "brewtest",
        github_packages_token: "ghp_test",
      )
      allow(Utils::Executable).to receive(:ensure!).and_return(Pathname("skopeo"))
      allow(github_packages).to receive(:load_schemas!)
      allow(github_packages).to receive(:preupload_check)

      expect do
        github_packages.upload_bottles(bottles_hash, keep_old: false, dry_run: false, warn_on_error: true)
      end.to output(<<~EOS).to_stdout
        ==> Upload progress: 1 formula(e) uploaded, 2 remaining
        ==> Upload progress: 2 formula(e) uploaded, 1 remaining
        ==> Upload progress: 3 formula(e) uploaded, 0 remaining
      EOS
    end
  end

  describe "#upload_image" do
    it "has `skopeo` fail instead of uploading another image index than the one a bottle block pins" do
      image = GitHubPackages::Image.new(root: Pathname("foo"), uri: "foo", package_url: "", index_sha256: "")

      expect { described_class.new.upload_image("user", "token", Pathname("skopeo"), image, dry_run: true) }
        .to output(/ --preserve-digests /).to_stdout
    end
  end

  describe "#copy_image" do
    def copy_image
      described_class.new.copy_image("brewtest", "ghp_test", Pathname("skopeo"), "oci:foo", "docker://ghcr.io/foo",
                                     multi_arch: "all", dry_run: false)
    end

    def upload_failure = ErrorDuringExecution.new(["skopeo"], status: 1)

    before { allow(Utils).to receive(:exponential_backoff_sleep) }

    it "gives `skopeo` the token as the destination credentials", :aggregate_failures do
      args = ["copy", "--retry-times=3", "--format=oci", "--multi-arch=all", "--preserve-digests", "oci:foo",
              "docker://ghcr.io/foo", "--dest-creds=brewtest:ghp_test"]
      expect(SystemCommand).to receive(:run).with(Pathname("skopeo"), hash_including(args:, must_succeed: true))
                                            .and_return(skopeo_result)

      expect { copy_image }.to output("\n").to_stdout
    end

    it "retries a failed upload after backing off", :aggregate_failures do
      failure = ->(*, **) { raise upload_failure }
      allow(SystemCommand).to receive(:run).and_invoke(failure, failure, ->(*, **) { skopeo_result })
      expect(Utils).to receive(:exponential_backoff_sleep).with(1).ordered
      expect(Utils).to receive(:exponential_backoff_sleep).with(2).ordered

      expect { copy_image }.to output("\n").to_stdout
    end

    it "gives up after ten failed uploads", :aggregate_failures do
      expect(SystemCommand).to receive(:run).exactly(10).times.and_raise(upload_failure)

      expect { copy_image }.to raise_error(SystemExit)
        .and output(/Cannot perform an upload to registry after retrying multiple times!/).to_stderr
    end
  end

  it "rejects an unknown bottle architecture before building a manifest" do
    tag = Utils::Bottles::Tag.from_symbol(:arm64_linux)

    expect { described_class.new.bottle_platform(tag, { "arch" => "unknown" }) }
      .to raise_error(TypeError, /unknown tab.*arch/)
  end

  describe "#build_image" do
    subject(:image_builder) do
      described_class.new.tap { |packages| allow(packages).to receive(:validate_schema!) }
    end

    def build_test_image(name, metadata)
      image_builder.build_image(
        "brewtest", "ghp_test", Pathname("skopeo"), name, metadata,
        keep_old: false, dry_run: true, warn_on_error: false, attestation_bundles: nil
      )
    end

    it "builds formulae that share a name in different taps in their own directories" do
      mktmpdir.cd do
        allow(image_builder).to receive(:puts)
        image = build_test_image("user/tap/testball", {
          "formula" => { "name" => "testball", "pkg_version" => "1.0" },
          "bottle"  => { "root_url" => "https://ghcr.io/v2/user/tap", "tags" => {} },
        })

        expect(image&.root).to eq(Pathname("user/tap/testball--1.0"))
      end
    end

    it "documents a formula in another tap with the GitHub remote of its tap", :aggregate_failures do
      mktmpdir.cd do
        image = T.let(nil, T.nilable(GitHubPackages::Image))
        expect do
          image = build_test_image("user/tap/testball", {
            "formula" => { "name" => "testball", "pkg_version" => "1.0",
                           "tap_git_remote" => "https://github.com/user/homebrew-tap" },
            "bottle"  => { "root_url" => "https://ghcr.io/v2/user/tap", "tags" => {} },
          })
        end.to output.to_stdout

        index = JSON.parse((Pathname("user/tap/testball--1.0/blobs/sha256")/image&.index_sha256.to_s).read)
        expect(index.dig("annotations", "org.opencontainers.image.documentation"))
          .to eq("https://github.com/user/homebrew-tap")
      end
    end

    context "when inspecting the published image" do
      def build_published_image(warn_on_error:)
        described_class.new.build_image(
          "brewtest", "ghp_test", Pathname("skopeo"), "testball",
          { "formula" => { "name" => "testball", "pkg_version" => "1.0" },
            "bottle"  => { "root_url" => "https://ghcr.io/v2/homebrew/core", "tags" => {} } },
          keep_old: false, dry_run: false, warn_on_error:, attestation_bundles: nil
        )
      end

      def image_uri = "docker://ghcr.io/homebrew/core/testball:1.0"

      it "skips an image that cannot be inspected when only warning about errors", :aggregate_failures do
        args = ["inspect", "--raw", image_uri, "--creds=brewtest:ghp_test"]
        expect(SystemCommand).to receive(:run)
          .with(Pathname("skopeo"), hash_including(args:))
          .and_return(skopeo_result(success: false, stderr: "unauthorized"))

        expect { expect(build_published_image(warn_on_error: true)).to be_nil }
          .to output("\n").to_stdout
          .and output(/#{image_uri} inspection returned an error, skipping upload\.\nunauthorized/).to_stderr
      end

      it "fails for an image that cannot be inspected" do
        allow(SystemCommand).to receive(:run).and_return(skopeo_result(success: false, stderr: "unauthorized"))

        expect { build_published_image(warn_on_error: false) }.to raise_error(SystemExit)
          .and output("\n").to_stdout
          .and output(/#{image_uri} inspection returned an error!\nunauthorized/).to_stderr
      end

      it "fails for an image that already exists" do
        allow(SystemCommand).to receive(:run).and_return(skopeo_result(stdout: "{}"))

        expect { build_published_image(warn_on_error: false) }.to raise_error(SystemExit)
          .and output("\n").to_stdout
          .and output(/#{image_uri} already exists!/).to_stderr
      end
    end

    def build_testball_manifests
      mktmpdir.cd do
        bottle = Pathname("testball--1.0.all.bottle.tar.gz")
        Zlib::GzipWriter.open(bottle) { |gz| gz.write("test") }

        image = T.let(nil, T.nilable(GitHubPackages::Image))
        expect do
          image = build_test_image("testball", {
            "formula" => {
              "name"             => "testball",
              "pkg_version"      => "1.0",
              "tap_git_path"     => "Formula/t/testball.rb",
              "tap_git_revision" => "abcdef",
              "desc"             => "Test formula",
              "license"          => "MIT",
              "homepage"         => "https://brew.sh/testball",
            },
            "bottle"  => {
              "root_url" => "https://ghcr.io/v2/homebrew/core",
              "rebuild"  => 0,
              "date"     => "2026-05-10T00:00:00Z",
              "tags"     => {
                "all"          => {
                  "local_filename" => bottle.to_s,
                  "tab"            => {
                    "arch"     => "arm64",
                    "built_on" => {
                      "os"         => "Macintosh",
                      "os_version" => "macOS 15",
                    },
                  },
                  "sbom"           => {
                    "documentDescribes" => ["SPDXRef-Compiler"],
                    "packages"          => [{ "SPDXID" => "SPDXRef-Compiler" }],
                    "relationships"     => [],
                  },
                  "installed_size" => 100,
                },
                "arm64_sonoma" => {
                  "local_filename" => bottle.to_s,
                  "tab"            => {
                    "arch"                    => "arm64",
                    "built_prefix"            => "/custom/prefix",
                    "linkage_files"           => ["bin/foo"],
                    "binary_relocation_files" => ["libexec/foo"],
                    "built_on"                => {
                      "os"         => "Macintosh",
                      "os_version" => "macOS 14",
                    },
                  },
                  "installed_size" => 100,
                },
              },
            },
          })
        end.to output.to_stdout

        index_json = JSON.parse(Pathname("testball--1.0/index.json").read)
        image_index_sha256 = index_json.fetch("manifests").first.fetch("digest").delete_prefix("sha256:")
        image_index = JSON.parse((Pathname("testball--1.0/blobs/sha256")/image_index_sha256).read)
        # A bottle block pins this digest, so it has to be that of the index uploaded.
        expect(image&.index_sha256).to eq(image_index_sha256)
        image_index.fetch("manifests").to_h do |manifest|
          [manifest.fetch("annotations").fetch("org.opencontainers.image.ref.name"), manifest]
        end
      end
    end

    it "omits platform metadata from image index descriptors for all bottles", :aggregate_failures do
      manifest = build_testball_manifests.fetch("1.0.all")
      expect(manifest).not_to have_key("platform")
      all_annotations = manifest.fetch("annotations")
      expect(JSON.parse(all_annotations.fetch("sh.brew.tab"))).not_to include("arch", "built_on")
      all_supplement = JSON.parse(all_annotations.fetch("sh.brew.sbom.supplement"))
      expect(all_supplement).to include(
        "documentDescribes" => include("SPDXRef-Bottle-testball"),
        "packages"          => include(
          include("SPDXID" => "SPDXRef-Compiler"),
          include(
            "SPDXID"    => "SPDXRef-Bottle-testball",
            "checksums" => [{
              "algorithm"     => "SHA256",
              "checksumValue" => all_annotations.fetch("sh.brew.bottle.digest"),
            }],
          ),
        ),
      )
    end

    it "retains the platform and tab metadata for platform-specific bottles", :aggregate_failures do
      manifest = build_testball_manifests.fetch("1.0.arm64_sonoma")
      expect(manifest)
        .to include("platform" => include("architecture" => "arm64", "os" => "darwin"))
      expect(JSON.parse(manifest.fetch("annotations").fetch("sh.brew.tab")))
        .to include(
          "arch"                    => "arm64",
          "built_prefix"            => "/custom/prefix",
          "linkage_files"           => ["bin/foo"],
          "binary_relocation_files" => ["libexec/foo"],
          "built_on"                => include("os" => "Macintosh"),
        )
    end

    shared_context "with attestation bundles" do
      # A real bundle from `publish-commit-bottles.yml` and a bottle it attests.
      let(:bundle) { (TEST_FIXTURE_DIR/"attestation/publish-commit-bottles.json").read.chomp }

      let(:bottle_sha256) { "6647e78fa0031ae48458496a4c46dee645fa8f8dda44d35f3a095627590e77b1" }

      let(:other_bundle) { (TEST_FIXTURE_DIR/"attestation/dispatch-build-bottle.json").read.chomp }

      let(:directory) { mktmpdir }

      let(:github_packages) { described_class.new }

      # Downloads the OCI schemas without uploading anything.
      def upload_no_bottles
        ENV["HOMEBREW_GITHUB_PACKAGES_USER"] = "brewtest"
        ENV["HOMEBREW_GITHUB_PACKAGES_TOKEN"] = "ghp_test"
        allow(Utils::Executable).to receive(:ensure!).with("skopeo", reason: "upload").and_return(Pathname("skopeo"))
        github_packages.upload_bottles({}, keep_old: false, dry_run: true, warn_on_error: false)
      end

      before do
        allow(Digest::SHA256).to receive(:file).and_call_original
        allow(Digest::SHA256).to receive(:file).with(attested_bottle = "gmp--6.3.0.arm64_linux.bottle.1.tar.gz")
                                               .and_return(instance_double(Digest::SHA256, hexdigest: bottle_sha256))
        # A bundle that attests the bottle's digest names the file it was signed as.
        allow(Digest::SHA256).to receive(:file).with("gmp--6.3.0.arm64_tahoe.bottle.1.tar.gz")
                                               .and_return(Digest::SHA256.file(attested_bottle))
        allow(github_packages).to receive(:validate_schema!)
      end

      # The image index and the manifests it lists, by name.
      sig {
        params(bundles: T.nilable(T::Array[String]), tag: String, formula_full_name: String, keep_old: T::Boolean,
               tap_git_remote: T.nilable(String))
          .returns([T::Hash[String, T.untyped], T::Hash[String, T::Hash[String, T.untyped]]])
      }
      def build_image(bundles, tag: "arm64_linux", formula_full_name: "gmp", keep_old: false, tap_git_remote: nil)
        local_filename = "gmp--6.3.0.#{tag}.bottle.1.tar.gz"
        tap = formula_full_name[%r{.+(?=/)}] || "homebrew/core"
        directory.cd do
          Zlib::GzipWriter.open(local_filename) { |gz| gz.write(tag) }
          image = github_packages.build_image(
            "brewtest", "ghp_test", Pathname("skopeo"), formula_full_name,
            { "formula" => { "name" => "gmp", "pkg_version" => "6.3.0", "tap_git_revision" => "abcdef",
                             "tap_git_remote" => tap_git_remote },
              "bottle"  => { "root_url" => "https://ghcr.io/v2/#{tap}",
                             "rebuild"  => 1,
                             "date"     => "2026-05-10T00:00:00Z",
                             "tags"     => { tag => { "local_filename" => local_filename,
                                                      "tab"            => { "arch" => "arm64" } } } } },
            keep_old:, dry_run: true, warn_on_error: false, attestation_bundles: bundles
          )
          blobs = Pathname("#{formula_full_name}--6.3.0-1/blobs/sha256")
          index = JSON.parse((blobs/image&.index_sha256.to_s).read)
          [index, index.fetch("manifests").filter_map do |descriptor|
            next unless (manifest_path = blobs/descriptor.fetch("digest").delete_prefix("sha256:")).file?

            [descriptor.fetch("annotations").fetch("org.opencontainers.image.ref.name"),
             JSON.parse(manifest_path.read)]
          end.to_h]
        end
      end
    end

    context "with attestation bundles" do
      include_context "with attestation bundles"

      it "publishes the bundle that attests a bottle in that bottle's own manifest" do
        _, manifests = build_image([other_bundle, bundle])

        expect(manifests.fetch("6.3.0.arm64_linux.1").fetch("annotations").fetch("sh.brew.attestation"))
          .to eq(bundle)
      end

      it "leaves the bundle out of the image index, which repeats a bottle's other annotations" do
        index, = build_image([bundle])

        expect(JSON.generate(index)).not_to include("sh.brew.attestation")
      end

      it "reports an OCI schema that fails to download" do
        # Without `--fail`, curl succeeds and outputs the body of an HTTP error.
        allow(Utils::Curl).to receive(:curl_output) do |*args|
          instance_double(SystemCommand::Result, success?: args.exclude?("--fail"), stdout: "429: Too Many Requests",
                                                 stderr: "curl: (22) The requested URL returned error: 429\n")
        end

        expect { upload_no_bottles }
          .to raise_error(RuntimeError, %r{https://.+/content-descriptor\.json download failed!\n.+ error: 429})
      end

      it "records the size of a manifest holding a bundle with multi-byte characters in bytes" do
        # `actions/attest` writes the dash that opens a checkpoint signature line unescaped.
        allow(Homebrew::Attestation).to receive(:verify_bottle_bundles).and_return(["\u2014", {}])
        index, = build_image(["unverified"])

        expect(index.fetch("manifests").fetch(0).fetch("size"))
          .to eq(directory.glob("gmp--6.3.0-1/blobs/sha256/*").map(&:size).max)
      end

      it "refuses a bottle whose digest no bundle attests" do
        allow(Digest::SHA256).to receive(:file).and_call_original

        expect { build_image([bundle]) }.to raise_error(SystemExit).and output(
          /gmp--6\.3\.0\.arm64_linux\.bottle\.1\.tar\.gz has no valid attestation bundle!\n.*None of in-toto/m,
        ).to_stderr
      end

      it "refuses a bundle that attests the bottle's digest under another name" do
        expect { build_image([bundle], tag: "arm64_tahoe") }
          .to raise_error(SystemExit).and output(/no attestation matches subject/).to_stderr
      end

      it "refuses to upload without any bundle" do
        expect { build_image([]) }.to raise_error(SystemExit).and output(/no attestation bundle/).to_stderr
      end

      it "publishes a third-party tap's bundle that the repository its remote names signed" do
        _, manifests = build_image([bundle], formula_full_name: "user/tap/gmp",
                                             tap_git_remote:    "https://github.com/Homebrew/homebrew-core.git")

        expect(manifests.fetch("6.3.0.arm64_linux.1").fetch("annotations").fetch("sh.brew.attestation"))
          .to eq(bundle)
      end

      it "publishes a bundle that the repository named by a tap's `ssh://` remote signed" do
        _, manifests = build_image([bundle], formula_full_name: "user/tap/gmp",
                                             tap_git_remote:    "ssh://git@github.com/Homebrew/homebrew-core.git")

        expect(manifests.fetch("6.3.0.arm64_linux.1").fetch("annotations").fetch("sh.brew.attestation"))
          .to eq(bundle)
      end

      it "refuses bundles that another repository than a third-party tap's signed" do
        expect { build_image([bundle], formula_full_name: "user/tap/gmp") }
          .to raise_error(SystemExit).and output(/source repository does not match/).to_stderr
      end

      it "refuses a manifest too large for GitHub Packages" do
        stub_const("GitHubPackages::MANIFEST_SIZE_LIMIT", bundle.bytesize)

        expect { build_image([bundle]) }.to raise_error(RuntimeError, "Image manifest too large!")
      end
    end

    context "with attestation bundles and OCI schema validation" do
      include_context "with attestation bundles"

      before do
        allow(Utils::Curl).to receive(:curl_output).with(
          any_args, %r{/opencontainers/image-spec/170393e57ed656f7f81c3070bfa8c3346eaa0a5a/schema/}
        ) do |*, url|
          instance_double(SystemCommand::Result, success?: true, stdout: fixture("oci/#{File.basename(url)}").read)
        end
        allow(github_packages).to receive(:validate_schema!).and_call_original
        upload_no_bottles
      end

      it "generates manifests the OCI schemas accept" do
        expect { build_image([bundle]) }.not_to raise_error
      end

      def build_image_described_as(description)
        directory.cd do
          github_packages.build_image(
            "brewtest", "ghp_test", Pathname("skopeo"), "gmp",
            { "formula" => { "name" => "gmp", "pkg_version" => "6.3.0", "desc" => description },
              "bottle"  => { "root_url" => "https://ghcr.io/v2/homebrew/core", "tags" => {} } },
            keep_old: false, dry_run: true, warn_on_error: false, attestation_bundles: nil
          )
        end
      end

      it "reports an image index the OCI schemas reject" do
        not_a_string = 1

        expect { build_image_described_as(not_a_string) }.to raise_error(SystemExit)
          .and output(%r{schema/image/index JSON schema validation failed!}).to_stderr
          .and output(/==> Errors\n.+==> JSON\n.+"org.opencontainers.image.description" => 1/m).to_stdout
      end
    end

    context "with attestation bundles and a published image" do
      include_context "with attestation bundles"

      let(:index) { build_image(nil, tag: "arm64_tahoe").first }

      before do
        allow(github_packages).to receive(:system_command).and_return(
          instance_double(SystemCommand::Result, stdout: JSON.pretty_generate(index), stderr: "",
                          status: instance_double(Process::Status, success?: true)),
        )
      end

      # Adds a bottle to the published image without running `skopeo` or downloading the OCI schemas.
      def upload_keeping_old
        ENV["HOMEBREW_GITHUB_PACKAGES_USER"] = "brewtest"
        ENV["HOMEBREW_GITHUB_PACKAGES_TOKEN"] = "ghp_test"
        allow(Utils::Executable).to receive(:ensure!).with("skopeo", reason: "upload").and_return(Pathname("skopeo"))
        allow(Utils::Curl).to receive(:curl_output) do |*, url|
          instance_double(SystemCommand::Result, success?: true, stdout: fixture("oci/#{File.basename(url)}").read)
        end
        local_filename = "gmp--6.3.0.arm64_linux.bottle.1.tar.gz"
        directory.cd do
          Zlib::GzipWriter.open(local_filename) { |gz| gz.write("arm64_linux") }
          tags = { "arm64_linux" => { "local_filename" => local_filename, "tab" => { "arch" => "arm64" } } }
          github_packages.upload_bottles(
            { "gmp" => { "formula" => { "name" => "gmp", "pkg_version" => "6.3.0" },
                         "bottle"  => { "root_url" => "https://ghcr.io/v2/homebrew/core", "rebuild" => 1,
                                        "date" => "2026-05-10T00:00:00Z", "tags" => tags } } },
            keep_old: true, dry_run: true, warn_on_error: false,
          )
        end
      end

      it "publishes the new manifests by digest before replacing the image index" do
        image = "docker://ghcr.io/homebrew/core/gmp"
        new_manifest = /--multi-arch=all \S+ oci:gmp--6\.3\.0-1:@1 #{image}@sha256:\h{64} /
        image_index = /--multi-arch=index-only \S+ oci:gmp--6\.3\.0-1:@0 #{image}:6\.3\.0-1 /

        expect { upload_keeping_old }.to output(/#{new_manifest}.+#{image_index}/m).to_stdout
      end

      it "refuses a bottle that the published image index already lists" do
        expect { build_image(nil, tag: "arm64_tahoe", keep_old: true) }.to raise_error(SystemExit)
          .and output(/A bottle JSON for arm64_tahoe is present, but it is already in the image index!/).to_stderr
          .and output.to_stdout
      end

      it "retains the descriptor without copying the old image" do
        kept_index, kept_manifests = build_image([bundle], keep_old: true)
        expect([kept_index.fetch("manifests").first, kept_manifests.transform_values do |manifest|
          manifest.fetch("annotations").key?("sh.brew.attestation")
        end]).to eq([index.fetch("manifests").fetch(0), { "6.3.0.arm64_linux.1" => true }])
      end
    end
  end
end
