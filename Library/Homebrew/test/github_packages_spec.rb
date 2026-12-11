# typed: true
# frozen_string_literal: true

require "attestation"
require "github_packages"

RSpec.describe GitHubPackages do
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

    it "does not interpret missing chart data as zero downloads" do
      allow(Utils::Curl).to receive(:curl_output).and_return(
        instance_double(SystemCommand::Result, success?: true, stdout: '<h3 title="100">100</h3>'),
      )

      expect(described_class.downloads("wget")).to be_nil
    end
  end

  describe "#upload_bottles" do
    it "reports progress when uploading many bottles" do
      github_packages = described_class.new
      events = []
      bottles_hash = {
        "foo" => {},
        "bar" => {},
        "baz" => {},
      }

      allow(Homebrew::EnvConfig).to receive_messages(
        github_packages_user:  "brewtest",
        github_packages_token: "ghp_test",
      )
      allow(github_packages).to receive(:load_schemas!)
      allow(Utils::Executable).to receive(:ensure!).and_return(Pathname("skopeo"))
      allow(github_packages).to receive(:build_image) do |_, _, _, formula_full_name, *_args, **_options|
        GitHubPackages::Image.new(root: Pathname(formula_full_name), uri: formula_full_name, package_url: "",
                                  index_sha256: "")
      end
      allow(github_packages).to receive(:preupload_check).and_return(["foo", nil])
      allow(github_packages).to receive(:upload_image) { |_, _, _, image, **_options|
        events << "Uploaded #{image.uri}"
      }
      allow(github_packages).to receive(:ohai) { |message| events << message }

      github_packages.upload_bottles(bottles_hash, keep_old: false, dry_run: false, warn_on_error: false)

      expect(events).to eq([
        "Uploaded foo",
        "Upload progress: 1 formula(e) uploaded, 2 remaining",
        "Uploaded bar",
        "Upload progress: 2 formula(e) uploaded, 1 remaining",
        "Uploaded baz",
        "Upload progress: 3 formula(e) uploaded, 0 remaining",
      ])
    end

    it "does not report progress when uploading fewer than three bottles" do
      github_packages = described_class.new
      events = []
      bottles_hash = {
        "foo" => {},
        "bar" => {},
      }

      allow(Homebrew::EnvConfig).to receive_messages(
        github_packages_user:  "brewtest",
        github_packages_token: "ghp_test",
      )
      allow(github_packages).to receive(:load_schemas!)
      allow(Utils::Executable).to receive(:ensure!).and_return(Pathname("skopeo"))
      allow(github_packages).to receive(:build_image) do |_, _, _, formula_full_name, *_args, **_options|
        GitHubPackages::Image.new(root: Pathname(formula_full_name), uri: formula_full_name, package_url: "",
                                  index_sha256: "")
      end
      allow(github_packages).to receive(:preupload_check).and_return(["foo", nil])
      allow(github_packages).to receive(:upload_image) { |_, _, _, image, **_options|
        events << "Uploaded #{image.uri}"
      }
      allow(github_packages).to receive(:ohai) { |message| events << message }

      github_packages.upload_bottles(bottles_hash, keep_old: false, dry_run: false, warn_on_error: false)

      expect(events).to eq([
        "Uploaded foo",
        "Uploaded bar",
      ])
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

    it "does not replace an image index that changed after `--keep-old` built on it" do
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

  describe "#authorization" do
    it "reads anonymously in a dry run, which pushes nothing" do
      expect(described_class.new.authorization("homebrew/core/hello", dry_run: true))
        .to eq(HOMEBREW_GITHUB_PACKAGES_AUTH)
    end

    it "exchanges the GitHub Packages credentials for a token to push one image's manifests" do
      allow(Homebrew::EnvConfig).to receive_messages(github_packages_user: "brewtest", github_packages_token: "ghp")
      allow(Utils::Curl).to receive(:curl)
        .with("--header", "Authorization: Basic #{["brewtest:ghp"].pack("m0")}",
              "https://ghcr.io/token?service=ghcr.io&scope=repository:homebrew/core/hello:pull,push",
              hash_including(:secrets))
        .and_return(instance_double(SystemCommand::Result, stdout: '{"token":"registry-token"}'))

      expect(described_class.new.authorization("homebrew/core/hello", dry_run: false)).to eq("Bearer registry-token")
    end
  end

  describe "#manifest" do
    it "rejects a manifest that is not the one its digest names" do
      allow(Utils::Curl).to receive(:curl).and_return(instance_double(SystemCommand::Result, stdout: "another"))

      expect do
        described_class.new.manifest("Bearer token", "homebrew/core/hello", "sha256:#{"a" * 64}",
                                     GitHubPackages::MANIFEST_MEDIA_TYPE)
      end.to raise_error(RuntimeError, /does not match its digest/)
    end
  end

  describe "#add_attestations" do
    let(:github_packages) { described_class.new }
    let(:manifests) do
      %w[arm64_tahoe x86_64_linux].to_h do |tag|
        manifest = JSON.pretty_generate({
          schemaVersion: 2,
          layers:        [{ digest: "sha256:#{tag}" }],
          annotations:   { "org.opencontainers.image.ref.name" => "1.0.#{tag}", "sh.brew.tab" => "{}" },
        })
        [Digest::SHA256.hexdigest(manifest), manifest]
      end
    end
    let(:index) do
      JSON.pretty_generate({
        schemaVersion: 2,
        manifests:     manifests.map do |sha256, manifest|
          { mediaType: GitHubPackages::MANIFEST_MEDIA_TYPE, digest: "sha256:#{sha256}", size: manifest.bytesize,
            annotations: { "sh.brew.tab" => "{}" } }
        end,
        annotations:   { "org.opencontainers.image.ref.name" => "1.0" },
      })
    end
    # A multi-byte character, as in the bundles `actions/attest` writes.
    let(:bundle) { "{\"mediaType\":\"bundle —\"}" }
    # The bottle's valid bundles, in order of preference.
    let(:bundles) { [bundle] }
    let(:attested_sha256) { manifests.keys.fetch(0) }
    # Manifests pushed to GitHub Packages by tag or digest, in order.
    let(:pushed) { {} }

    before do
      allow(github_packages).to receive(:authorization).and_return("Bearer token")
      allow(github_packages).to receive(:manifest) { pushed.fetch("1.0", index) }
      allow(Utils::Curl).to receive(:curl) do |*args, **_options|
        path = args.fetch(args.index("--data-binary") + 1).delete_prefix("@")
        pushed[args.last.split("/").last] = File.read(path)
      end
      allow(Utils).to receive(:exponential_backoff_sleep)
    end

    sig { params(dry_run: T::Boolean).returns(String) }
    def add_attestations(dry_run: false)
      github_packages.add_attestations("homebrew/core/testball", "1.0", index, manifests,
                                       { attested_sha256 => bundles }, dry_run:)
    end

    it "pushes a manifest for the bottle that only adds its bundle" do
      add_attestations
      published = JSON.parse(manifests.fetch(attested_sha256))
      published["annotations"] = { "org.opencontainers.image.ref.name" => "1.0.arm64_tahoe",
                                   "sh.brew.attestation" => bundle, "sh.brew.tab" => "{}" }

      expect(pushed.first).to eq([Digest::SHA256.hexdigest(pushed.values.fetch(0)).prepend("sha256:"),
                                  JSON.pretty_generate(published)])
    end

    it "pushes an image index last that only lists the new manifest in place of the one it replaces" do
      add_attestations
      published = JSON.parse(index)
      published["manifests"][0].merge!("digest" => pushed.keys.fetch(0), "size" => pushed.values.fetch(0).bytesize)

      expect(pushed.to_a.last).to eq(["1.0", JSON.pretty_generate(published)])
    end

    it "returns the digest of the image index it pushed, for the bottle block to pin" do
      expect(add_attestations).to eq(Digest::SHA256.hexdigest(pushed.fetch("1.0")))
    end

    it "prints what it would push in a dry run" do
      expect { add_attestations(dry_run: true) }
        .to output(%r{manifests/sha256:\h{64}\n.*index\.v1\+json.*manifests/1\.0\n\z}m).to_stdout
    end

    it "pushes nothing in a dry run" do
      expect(Utils::Curl).not_to receive(:curl)

      expect { add_attestations(dry_run: true) }.to output.to_stdout
    end

    it "pushes nothing again once the tag has the image index an earlier run pushed" do
      index_sha256 = add_attestations
      expect(Utils::Curl).not_to receive(:curl)

      expect(add_attestations).to eq(index_sha256)
    end

    it "pushes nothing again once the tag has the image index of an earlier run that chose another bundle" do
      index_sha256 = add_attestations
      bundles.unshift("{\"mediaType\":\"a bundle listed since\"}")
      expect(Utils::Curl).not_to receive(:curl)

      expect(add_attestations).to eq(index_sha256)
    end

    it "adds a bundle listed since to the image index of an earlier run that stopped before it was pinned" do
      add_attestations
      github_packages.add_attestations("homebrew/core/testball", "1.0", index, manifests,
                                       manifests.transform_values { bundles }, dry_run: false)

      expect(pushed.fetch("1.0")).not_to include(*manifests.keys)
    end

    it "refuses to replace an image index other than the one the bottle block pins" do
      allow(github_packages).to receive(:manifest).and_return("an image index `--keep-old` added bottles to")
      expect(Utils::Curl).not_to receive(:curl)

      expect { add_attestations }.to raise_error(RuntimeError, /no longer the image index its bottle block pins/)
    end

    it "refuses a manifest that it cannot rewrite byte for byte, as more than the bundle would change" do
      manifests[attested_sha256] = JSON.generate(JSON.parse(manifests.fetch(attested_sha256)))

      expect { add_attestations }.to raise_error(RuntimeError, /change in more than its attestation bundle/)
    end

    it "refuses a manifest that already has another bundle" do
      manifest = JSON.parse(manifests.fetch(attested_sha256))
      manifest["annotations"]["sh.brew.attestation"] = "another bundle"
      manifests[attested_sha256] = JSON.pretty_generate(manifest)

      expect { add_attestations }.to raise_error(RuntimeError, /change in more than its attestation bundle/)
    end

    it "refuses an image index that it cannot rewrite byte for byte" do
      expect do
        github_packages.add_attestations("homebrew/core/testball", "1.0", JSON.generate(JSON.parse(index)),
                                         manifests, { attested_sha256 => bundles }, dry_run: false)
      end.to raise_error(RuntimeError, /image index cannot be rewritten byte for byte/)
    end

    it "reads the tag again while GitHub Packages still serves the image index it had" do
      reads = 0
      allow(github_packages).to receive(:manifest) do
        next index if (reads += 1) == 2

        pushed.fetch("1.0", index)
      end

      expect(add_attestations).to eq(Digest::SHA256.hexdigest(pushed.fetch("1.0")))
    end

    it "reads the tag again if GitHub Packages fails to serve it straight after the push" do
      reads = 0
      allow(github_packages).to receive(:manifest) do
        raise ErrorDuringExecution.new(["curl"], status: 22) if (reads += 1) == 2

        pushed.fetch("1.0", index)
      end

      expect(add_attestations).to eq(Digest::SHA256.hexdigest(pushed.fetch("1.0")))
    end

    it "fails if GitHub Packages does not serve the image index it pushed" do
      allow(github_packages).to receive(:manifest).and_return(index)

      expect { add_attestations }.to raise_error(RuntimeError, /not the image index that was pushed/)
    end
  end

  describe "#build_image" do
    it "builds formulae that share a name in different taps in their own directories" do
      mktmpdir.cd do
        github_packages = Class.new(GitHubPackages) do
          private

          def validate_schema!(_schema_uri, _json); end
        end.new
        allow(github_packages).to receive(:puts)

        expect(github_packages.build_image(
          "brewtest", "ghp_test", Pathname("skopeo"), "user/tap/testball",
          { "formula" => { "name" => "testball", "pkg_version" => "1.0" },
            "bottle"  => { "root_url" => "https://ghcr.io/v2/user/tap", "tags" => {} } },
          keep_old: false, dry_run: true, warn_on_error: false, attestation_bundles: nil
        )&.root).to eq(Pathname("user/tap/testball--1.0"))
      end
    end

    it "omits platform metadata from image index descriptors for all bottles" do
      mktmpdir.cd do
        bottle = Pathname("testball--1.0.all.bottle.tar.gz")
        Zlib::GzipWriter.open(bottle) { |gz| gz.write("test") }

        github_packages = Class.new(GitHubPackages) do
          private

          def validate_schema!(_schema_uri, _json); end
        end.new

        image = T.let(nil, T.nilable(GitHubPackages::Image))
        expect do
          image = github_packages.build_image("brewtest", "ghp_test", Pathname("skopeo"), "testball",
                                              {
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
                                              },
                                              keep_old: false, dry_run: true, warn_on_error: false,
                                              attestation_bundles: nil)
        end.to output.to_stdout

        index_json = JSON.parse(Pathname("testball--1.0/index.json").read)
        image_index_sha256 = index_json.fetch("manifests").first.fetch("digest").delete_prefix("sha256:")
        image_index = JSON.parse((Pathname("testball--1.0/blobs/sha256")/image_index_sha256).read)
        # A bottle block pins this digest, so it has to be that of the index uploaded.
        expect(image&.index_sha256).to eq(image_index_sha256)
        manifests_by_tag = image_index.fetch("manifests").to_h do |manifest|
          [manifest.fetch("annotations").fetch("org.opencontainers.image.ref.name"), manifest]
        end

        expect(manifests_by_tag.fetch("1.0.all")).not_to have_key("platform")
        expect(JSON.parse(manifests_by_tag.fetch("1.0.all").fetch("annotations").fetch("sh.brew.tab")))
          .not_to include("arch", "built_on")
        all_annotations = manifests_by_tag.fetch("1.0.all").fetch("annotations")
        all_supplement = JSON.parse(all_annotations.fetch("sh.brew.sbom.supplement"))
        all_package_ids = all_supplement.fetch("packages").map { |package| package.fetch("SPDXID") }
        expect(all_package_ids).to include("SPDXRef-Compiler", "SPDXRef-Bottle-testball")
        expect(all_supplement.fetch("documentDescribes")).to include("SPDXRef-Bottle-testball")
        expect(all_supplement.fetch("packages").find do |package|
          package.fetch("SPDXID") == "SPDXRef-Bottle-testball"
        end.fetch("checksums")).to eq([
          {
            "algorithm"     => "SHA256",
            "checksumValue" => all_annotations.fetch("sh.brew.bottle.digest"),
          },
        ])
        expect(manifests_by_tag.fetch("1.0.arm64_sonoma"))
          .to include("platform" => include("architecture" => "arm64", "os" => "darwin"))
        expect(JSON.parse(manifests_by_tag.fetch("1.0.arm64_sonoma").fetch("annotations").fetch("sh.brew.tab")))
          .to include(
            "arch"                    => "arm64",
            "built_prefix"            => "/custom/prefix",
            "linkage_files"           => ["bin/foo"],
            "binary_relocation_files" => ["libexec/foo"],
            "built_on"                => include("os" => "Macintosh"),
          )
      end
    end

    context "with attestation bundles" do
      # A real bundle from `publish-commit-bottles.yml` and a bottle it attests.
      let(:bundle) { (TEST_FIXTURE_DIR/"attestation/publish-commit-bottles.json").read.chomp }
      let(:bottle_sha256) { "6647e78fa0031ae48458496a4c46dee645fa8f8dda44d35f3a095627590e77b1" }
      let(:other_bundle) { (TEST_FIXTURE_DIR/"attestation/dispatch-build-bottle.json").read.chomp }
      let(:directory) { mktmpdir }
      let(:github_packages) do
        Class.new(GitHubPackages) do
          public :load_schemas!
        end.new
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
        params(bundles: T.nilable(T::Array[String]), tag: String, formula_full_name: String, keep_old: T::Boolean)
          .returns([T::Hash[String, T.untyped], T::Hash[String, T::Hash[String, T.untyped]]])
      }
      def build_image(bundles, tag: "arm64_linux", formula_full_name: "gmp", keep_old: false)
        local_filename = "gmp--6.3.0.#{tag}.bottle.1.tar.gz"
        tap = formula_full_name[%r{.+(?=/)}] || "homebrew/core"
        directory.cd do
          Zlib::GzipWriter.open(local_filename) { |gz| gz.write(tag) }
          image = github_packages.build_image(
            "brewtest", "ghp_test", Pathname("skopeo"), formula_full_name,
            { "formula" => { "name" => "gmp", "pkg_version" => "6.3.0", "tap_git_revision" => "abcdef" },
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

      it "publishes the bundle that attests a bottle in that bottle's own manifest" do
        _, manifests = build_image([other_bundle, bundle])

        expect(manifests.fetch("6.3.0.arm64_linux.1").fetch("annotations").fetch("sh.brew.attestation"))
          .to eq(bundle)
      end

      it "leaves the bundle out of the image index, which repeats a bottle's other annotations" do
        index, = build_image([bundle])

        expect(JSON.generate(index)).not_to include("sh.brew.attestation")
      end

      it "generates manifests the OCI schemas accept", :needs_network do
        require "json_schemer"
        allow(github_packages).to receive(:validate_schema!).and_call_original
        github_packages.load_schemas!

        expect { build_image([bundle]) }.not_to raise_error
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

      it "refuses bundles for a tap with no trust policy" do
        expect { build_image([bundle], formula_full_name: "user/tap/gmp") }
          .to raise_error(SystemExit).and output(%r{no trust policy for user/homebrew-tap}).to_stderr
      end

      it "refuses a manifest too large for GitHub Packages" do
        stub_const("GitHubPackages::MANIFEST_SIZE_LIMIT", bundle.bytesize)

        expect { build_image([bundle]) }.to raise_error(RuntimeError, "Image manifest too large!")
      end

      it "retains the published descriptor without copying the old image into the local layout" do
        index, = build_image(nil, tag: "arm64_tahoe")
        allow(github_packages).to receive(:system_command).and_return(
          instance_double(SystemCommand::Result, stdout: JSON.pretty_generate(index), stderr: "",
                          status: instance_double(Process::Status, success?: true)),
        )
        kept_index, kept_manifests = build_image([bundle], keep_old: true)

        expect([kept_index.fetch("manifests").first, kept_manifests.transform_values do |manifest|
          manifest.fetch("annotations").key?("sh.brew.attestation")
        end]).to eq([index.fetch("manifests").fetch(0),
                     { "6.3.0.arm64_linux.1" => true }])
      end
    end
  end
end
