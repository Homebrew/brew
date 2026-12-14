# typed: true
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/mirror-attestations"

RSpec.describe Homebrew::DevCmd::MirrorAttestations do
  it_behaves_like "parseable arguments"

  describe "#run" do
    # A real bundle of the backfill and the bottle it attests.
    let(:bundle) { (TEST_FIXTURE_DIR/"attestation/backfill.json").read }
    let(:formula_path) { mktmpdir/"figlet.rb" }
    let(:published_annotations) { {} }
    let(:github_packages) do
      instance_double(GitHubPackages, authorization: "Bearer token", manifest:, add_attestations: "b" * 64)
    end
    let(:listed) { { "trailofbits" => { digest => [bundle] } } }

    def digest = "0ebfa147cd1a513a86323167ab696a94b490dcd215d6685188bc376bf1313953"
    def manifest = JSON.generate({ annotations: published_annotations })

    before do
      tag = Utils::Bottles::Tag.from_symbol(:arm64_ventura)
      index = instance_double(
        Resource::BottleManifest,
        fetch: Pathname("index"), version: "2.2.5", image_ref: "2.2.5.arm64_ventura",
        platform_manifest_sha256s: { ["2.2.5.arm64_ventura", digest] => "manifest-sha256" },
        cached_download: instance_double(Pathname, read: "index")
      )
      bottle = instance_double(
        Bottle,
        tag:, github_packages_manifest_resource: index,
        resource: instance_double(Resource, checksum: Checksum.new(digest)),
        url: "https://ghcr.io/v2/homebrew/core/figlet/blobs/sha256:#{digest}",
        filename: instance_double(Bottle::Filename, name: "figlet", version: "2.2.5", tag: "arm64_ventura",
                                                    to_s: "figlet--2.2.5.arm64_ventura.bottle.tar.gz")
      )
      bottle_specification = instance_double(
        BottleSpecification,
        manifest_sha256: "a" * 64, checksums: [{}],
        collector: instance_double(Utils::Bottles::Collector, tags: [tag])
      )
      formula_path.write <<~RUBY
        bottle do
          manifest_sha256 "#{"a" * 64}"
          sha256 arm64_ventura: "#{digest}"
        end
      RUBY
      allow(CoreTap).to receive(:instance)
        .and_return(instance_double(CoreTap, installed?: true, name: "homebrew/core", formula_names: ["figlet"]))
      allow(Formulary).to receive(:factory).with("homebrew/core/figlet").and_return(
        instance_double(Formula, name: "figlet", pkg_version: PkgVersion.parse("2.2.5"), path: formula_path,
                                 bottle_specification:, bottle_for_tag: bottle),
      )
      allow(GitHubPackages).to receive(:new).and_return(github_packages)
      allow(Homebrew::Attestation).to receive(:bulk_list_bundles) { |organisation, _| listed.fetch(organisation, {}) }
      allow(Utils::Git).to receive_messages(set_name_email!: nil, setup_gpg!: nil)
      allow(SystemCommand).to receive(:safe_system)
    end

    sig { params(args: String).void }
    def mirror(*args)
      expect { described_class.new(args).run }.to output.to_stdout
    end

    it "publishes the listed bundle that verifies for a bottle without one" do
      expect(github_packages).to receive(:add_attestations)
        .with("homebrew/core/figlet", "2.2.5", "index", { "manifest-sha256" => manifest },
              { "manifest-sha256" => [bundle] }, dry_run: false)

      mirror
    end

    it "mirrors a formula named with its tap" do
      expect(github_packages).to receive(:add_attestations)

      mirror "homebrew/core/figlet"
    end

    context "when several listed bundles verify" do
      let(:listed) do
        other = (TEST_FIXTURE_DIR/"attestation/publish-commit-bottles.json").read
        { "trailofbits" => { digest => [bundle, other, bundle.chomp] } }
      end

      it "offers each of them, as an interrupted run may have published another than the first" do
        expect(github_packages).to receive(:add_attestations)
          .with("homebrew/core/figlet", "2.2.5", "index", { "manifest-sha256" => manifest },
                { "manifest-sha256" => [bundle.chomp, bundle] }, dry_run: false)

        mirror
      end
    end

    it "pins the new image index in the bottle block" do
      mirror

      expect(formula_path.read).to include(%Q(  manifest_sha256 "#{"b" * 64}"\n  sha256 arm64_ventura:))
    end

    it "pins the new image index in a bottle block whose pin has a trailing comment" do
      formula_path.write formula_path.read.sub(/(manifest_sha256 .*)$/, "\\1 # pinned")
      mirror

      expect(formula_path.read).to include(%Q(  manifest_sha256 "#{"b" * 64}" # pinned\n))
    end

    it "does not pin a bottle block that has changed to pin another image index since it was read" do
      formula_path.write formula_path.read.sub("a" * 64, "c" * 64)

      expect { mirror }.not_to(change(formula_path, :read))
    end

    it "commits the pin as a bottle update" do
      expect(SystemCommand).to receive(:safe_system)
        .with("git", "-C", formula_path.dirname.to_s, "commit", "--quiet",
              "--message=figlet: update 2.2.5 bottle.", "--", formula_path.to_s)

      mirror
    end

    context "when the pin cannot be committed" do
      before do
        allow(SystemCommand).to receive(:safe_system).and_raise(ErrorDuringExecution.new(["git"], status: 1))
      end

      it "restores the bottle block, for a later run to pin and commit the published image index" do
        expect { mirror }.not_to(change(formula_path, :read))
      end

      it "counts the bottle as published but not pinned, which an install does not see" do
        expect { described_class.new([]).run }
          .to output(/^0 of 1 .*^\| Published by this run but not pinned \| 1 \|$.*^- figlet: /m).to_stdout
      end

      it "fails once the run is over" do
        mirror

        expect(Homebrew).to have_failed
      end
    end

    it "says that coverage is incomplete if the run stops early" do
      allow(Homebrew::Attestation).to receive(:bulk_list_bundles).and_raise("listing failed")

      expect { described_class.new([]).run }
        .to raise_error("listing failed").and output(/^0 of 0 .*\nThe run stopped early, /).to_stdout
    end

    it "does not say that the coverage of a completed run is incomplete" do
      expect { described_class.new([]).run }.not_to output(/stopped early/).to_stdout
    end

    it "restores the bottle block if it is interrupted while the pin is committed" do
      allow(SystemCommand).to receive(:safe_system).and_raise(Interrupt)

      expect do
        mirror
      rescue Interrupt
        nil
      end.not_to(change(formula_path, :read))
    end

    it "mirrors a formula that is named twice once" do
      expect(github_packages).to receive(:add_attestations).once

      mirror "figlet", "homebrew/core/figlet"
    end

    it "pins nothing in a dry run" do
      expect { mirror "--dry-run" }.not_to(change(formula_path, :read))
    end

    it "reports coverage and a census of the bundles' signers, formats, log entries and sizes" do
      signer = "https://github.com/trailofbits/homebrew-brew-verify/.github/workflows/backfill_signatures.yml" \
               "@refs/heads/main"

      expect { described_class.new(["--dry-run"]).run }.to output(<<~EOS).to_stdout
        ## Bottle attestations on GitHub Packages (dry run)

        0 of 1 current bottles have a valid attestation published.

        | Bottles | Count |
        |---|---|
        | Valid attestation to publish | 1 |

        | Signer | Bundle format | Log entry | Bottles | Bundle bytes |
        |---|---|---|---|---|
        | #{signer} | application/vnd.dev.sigstore.bundle+json;version=0.2 | dsse 0.0.1 | 1 | #{bundle.bytesize} |
      EOS
    end

    it "adds the report to the GitHub Actions job summary" do
      ENV["GITHUB_STEP_SUMMARY"] = (formula_path.dirname/"summary.md").to_s
      mirror "--dry-run"

      expect(Pathname(ENV.fetch("GITHUB_STEP_SUMMARY")).read).to include("| Valid attestation to publish | 1 |")
    end

    context "when the bottle's manifest already has a bundle that verifies" do
      let(:published_annotations) { { "sh.brew.attestation" => bundle } }

      it "leaves the bottle alone", :aggregate_failures do
        expect(github_packages).not_to receive(:add_attestations)

        expect { described_class.new([]).run }.to output(/^\| Already published \| 1 \|$/).to_stdout
      end
    end

    context "when the bottle's manifest already has a bundle that does not verify" do
      let(:published_annotations) do
        { "sh.brew.attestation" => (TEST_FIXTURE_DIR/"attestation/publish-commit-bottles.json").read }
      end

      it "fails the formula without replacing the bundle", :aggregate_failures do
        expect(github_packages).not_to receive(:add_attestations)

        expect { described_class.new([]).run }.to output(/^\| Failed \| 1 \|$/).to_stdout
      end
    end

    context "when homebrew-core's attestations for the bottle hold no bundle" do
      let(:listed) { { "Homebrew" => { digest => [] }, "trailofbits" => { digest => [bundle] } } }

      it "publishes the backfill's" do
        expect { described_class.new([]).run }.to output(/^\| Published by this run \| 1 \|$/).to_stdout
      end
    end

    context "when no bundle listed for homebrew-core's organisation verifies" do
      let(:listed) do
        { "Homebrew"    => { digest => [(TEST_FIXTURE_DIR/"attestation/publish-commit-bottles.json").read] },
          "trailofbits" => { digest => [bundle] } }
      end

      it "publishes the backfill's" do
        expect(github_packages).to receive(:add_attestations)
          .with(anything, anything, anything, anything, { "manifest-sha256" => [bundle] }, dry_run: false)

        mirror
      end
    end

    context "when both organisations list a bundle that verifies" do
      let(:listed) { { "Homebrew" => { digest => [bundle] }, "trailofbits" => { digest => [bundle.chomp] } } }

      it "publishes the one listed for homebrew-core's" do
        expect(github_packages).to receive(:add_attestations)
          .with(anything, anything, anything, anything, { "manifest-sha256" => [bundle, bundle.chomp] },
                dry_run: false)

        mirror
      end
    end

    context "when no listed bundle verifies" do
      let(:listed) do
        { "Homebrew" => { digest => [(TEST_FIXTURE_DIR/"attestation/publish-commit-bottles.json").read] } }
      end

      it "only counts a bottle for a system Homebrew no longer builds bottles for, which cannot be rebottled" do
        expect { described_class.new([]).run }.to output(
          /^\| Without a valid attestation for a system no longer built \| 1 \|$(?!.*^- )/m,
        ).to_stdout
      end

      it "names the bottle to rebottle and publishes nothing", :aggregate_failures do
        allow(Homebrew::Attestation).to receive(:required?).and_return(true)
        expect(github_packages).not_to receive(:add_attestations)

        expect { described_class.new([]).run }.to output(
          /^\| Without a valid attestation \| 1 \|$.*^- figlet--2\.2\.5\.arm64_ventura\.bottle\.tar\.gz: /m,
        ).to_stdout
      end
    end

    it "fails once the run is over if a formula's bottles could not be mirrored", :aggregate_failures do
      allow(github_packages).to receive(:add_attestations).and_raise("homebrew/core/figlet:2.2.5 moved")
      expect { described_class.new([]).run }.to output(/^\| Failed \| 1 \|$.*^- figlet: .*moved$/m).to_stdout

      expect(Homebrew).to have_failed
    end

    it "lists attestations again after a GitHub API error" do
      allow(Utils).to receive(:exponential_backoff_sleep)
      attempts = 0
      allow(Homebrew::Attestation).to receive(:bulk_list_bundles) do |organisation, _|
        raise GitHub::API::Error, "502 Bad Gateway" if (attempts += 1) == 1

        listed.fetch(organisation, {})
      end

      expect { described_class.new([]).run }.to output(/^\| Published by this run \| 1 \|$/).to_stdout
    end

    it "does not retry without GitHub credentials", :aggregate_failures do
      allow(Utils).to receive(:exponential_backoff_sleep)
      expect(Homebrew::Attestation).to receive(:bulk_list_bundles).once
                                                                  .and_raise(GitHub::API::MissingAuthenticationError)

      expect { mirror }.to raise_error(GitHub::API::MissingAuthenticationError)
    end
  end
end
