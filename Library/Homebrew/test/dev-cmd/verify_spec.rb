# typed: true
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/verify"

RSpec.describe Homebrew::DevCmd::Verify do
  subject(:command) { described_class.new(["thirdparty/tap/fformula-name"]) }

  it_behaves_like "parseable arguments"

  it "checks whether a Formula has a bottle to verify", :integration_test do
    setup_test_formula "testball"

    expect { brew "verify", "testball" }
      .to output(/Bottle for tag .* is unavailable\./).to_stderr
      .and be_a_success
  end

  describe "#run" do
    def bottle_tag = Utils::Bottles::Tag.from_symbol(:arm64_linux)

    let(:formula) do
      tap = Tap.fetch("thirdparty", "tap")
      path = Formulary.find_formula_in_tap("fformula-name", tap)
      Class.new(Formula) do
        url "https://brew.sh/fformula-name-1.0.tar.gz"
      end.new("fformula-name", path, :stable, tap:)
    end
    # The JSON API names a bottle's own manifest, so there is no index to fetch first.
    let(:manifest) do
      instance_double(Resource::BottleManifest, downloaded_and_valid?: true, checksum: Checksum.new("b" * 64),
                      cached_download: HOMEBREW_CACHE/"manifest", :manifest_annotations= => nil)
    end
    let(:bottle) do
      instance_double(
        Bottle,
        name:                                       "fformula-name",
        tag:                                        bottle_tag,
        resource:                                   instance_double(Resource, checksum: Checksum.new("a" * 64)),
        github_packages_manifest_resource:          manifest,
        github_packages_platform_manifest_resource: manifest,
        filename:                                   "fformula-name--1.0.arm64_linux.bottle.tar.gz",
      )
    end
    let(:args) do
      object_double(
        command.args,
        deps?:                false,
        named:                instance_double(Homebrew::CLI::NamedArgs, to_formulae: [formula]),
        no_named?:            false,
        os_arch_combinations: [[Homebrew::SimulateSystem.current_os, Homebrew::SimulateSystem.current_arch]],
        bottle_tag:           nil,
        force?:               false,
        json?:                false,
        tap:                  nil,
      )
    end

    def stub_download_queue
      instance_double(Homebrew::DownloadQueue, enqueue: nil, fetch: nil, shutdown: nil).tap do |download_queue|
        allow(Homebrew::DownloadQueue).to receive(:new).and_return(download_queue)
      end
    end

    before do
      allow(command).to receive(:args).and_return(args)
      allow(formula).to receive(:bottle_for_tag).and_return(bottle)
      stub_download_queue
      allow(Homebrew::Attestation).to receive(:check_formula_attestation).and_return({})
      allow(Homebrew).to receive(:failed=)
    end

    it "reports a bottle whose attestation verifies" do
      expect { command.run }
        .to output(/has a valid attestation/).to_stdout
    end

    it "prints only JSON to stdout with `--json`" do
      allow(args).to receive(:json?).and_return(true)

      expect { command.run }.to output("[{}]\n").to_stdout
    end

    it "marks the command as failed for unsupported taps", :aggregate_failures do
      allow(Homebrew::Attestation).to receive(:check_formula_attestation)
        .and_raise(Homebrew::Attestation::UnsupportedTapError, "tap cannot be attested safely")
      expect(Homebrew).to receive(:failed=).with(true)

      expect { command.run }
        .to output(/tap cannot be attested safely/).to_stderr
    end

    context "with a bottle that has no attestation" do
      before do
        allow(Homebrew::Attestation).to receive(:check_formula_attestation)
          .and_raise(Homebrew::Attestation::MissingAttestationError, "attestation not found")
      end

      it "only warns about one for a system that needs none" do
        allow(bottle).to receive(:tag).and_return(Utils::Bottles::Tag.from_symbol(:big_sur))
        allow(Homebrew::Attestation).to receive(:bottle_tap).and_return(CoreTap.instance)

        expect { command.run }
          .to output(/Warning: .* has no attestation, which a bottle of its tap for big_sur does not need\./)
          .to_stderr
      end

      it "only warns about one from a third-party tap that does not attest" do
        allow(Homebrew::Attestation).to receive(:bottle_tap).and_return(Tap.fetch("thirdparty", "tap"))

        expect { command.run }
          .to output(/Warning: .* has no attestation, which a bottle of its tap for arm64_linux does not need\./)
          .to_stderr
      end
    end

    context "with a bottle manifest listed in an index" do
      let(:index) do
        instance_double(Resource::BottleManifest, downloaded_and_valid?: false, :manifest_annotations= => nil,
                                                  cached_download:       HOMEBREW_CACHE/"index")
      end

      before do
        allow(bottle).to receive(:github_packages_manifest_resource).and_return(index)
        allow(manifest).to receive(:downloaded_and_valid?).and_return(false, true)
      end

      it "fetches the index and then the manifest before verifying the bottle", :aggregate_failures do
        download_queue = stub_download_queue
        expect(download_queue).to receive(:enqueue).with(index).ordered
        expect(download_queue).to receive(:enqueue).with(manifest).ordered
        expect(Homebrew::Attestation).to receive(:check_formula_attestation).ordered.and_return({})
        expect { command.run }.to output(/has a valid attestation/).to_stdout
      end

      it "reports a bottle whose index cannot be fetched and carries on" do
        allow(bottle).to receive(:github_packages_platform_manifest_resource).and_return(nil)

        expect { command.run }
          .to output(/Failed to verify .*The manifest that holds its attestation could not be fetched\./m).to_stderr
      end
    end

    it "verifies for the bottle's checksum in the formula without downloading the bottle", :aggregate_failures do
      expect(stub_download_queue).not_to receive(:enqueue)

      expect { command.run }
        .to output(/has a valid attestation/).to_stdout
    end

    it "fetches cached manifests again with `--force`", :aggregate_failures do
      allow(args).to receive(:force?).and_return(true)
      download_queue = instance_double(Homebrew::DownloadQueue, fetch: nil, shutdown: nil)
      expect(Homebrew::DownloadQueue).to receive(:new).with(force: true).and_return(download_queue)
      expect(download_queue).to receive(:enqueue).with(manifest).twice

      expect { command.run }
        .to output(/has a valid attestation/).to_stdout
    end

    it "reports a bottle whose manifest cannot be fetched and carries on" do
      allow(manifest).to receive(:downloaded_and_valid?).and_return(false)

      expect { command.run }
        .to output(/Failed to verify .*The manifest that holds its attestation could not be fetched\./m).to_stderr
    end

    it "reports a bottle whose manifest cannot be read and carries on" do
      allow(bottle).to receive(:github_packages_platform_manifest_resource)
        .and_raise(Resource::BottleManifest::Error, "Couldn't find manifest matching bottle checksum.")

      expect { command.run }
        .to output(/Failed to verify .*Couldn't find manifest matching bottle checksum\./m).to_stderr
    end

    it "requires a formula or a tap" do
      allow(args).to receive(:no_named?).and_return(true)

      expect { command.run }.to raise_error(UsageError, /requires either/)
    end

    context "with `--tap`" do
      let(:tap) { Tap.fetch("thirdparty", "tap") }

      before do
        allow(args).to receive_messages(tap: tap.name, no_named?: true)
        allow(Tap).to receive(:fetch).and_return(tap)
        allow(tap).to receive_messages(installed?: true, formula_names: ["fformula-name"])
        allow(Formulary).to receive(:factory).and_return(formula)
        allow(formula).to receive(:bottle_specification).and_return(
          instance_double(BottleSpecification, collector: instance_double(Utils::Bottles::Collector,
                                                                          tags: [bottle_tag])),
        )
      end

      # What the JSON API for the bottle's own platform has for a homebrew/core formula.
      def stub_core_api(bottle_checksum:, bottle_manifest_checksum:, api_revision: "a1b2c3")
        allow(tap).to receive_messages(core_tap?: true, git_head: "a1b2c3")
        allow(Homebrew::API::Internal).to receive(:formula_tap_git_head).and_return(api_revision)
        allow(Homebrew::API::Internal).to receive(:formula_hash) do
          if Homebrew::SimulateSystem.current_tag == bottle_tag
            { "bottle_checksum" => bottle_checksum, "bottle_manifest_checksum" => bottle_manifest_checksum }
          end
        end
      end

      it "reports how many bottles of every formula in the tap have a valid attestation" do
        expect { command.run }
          .to output(/1 of 1 bottles have a valid attestation\n0 have none .*\n0 failed\.\n.*\nFetched 0 manifests/)
          .to_stdout
      end

      it "leaves out a disabled formula, which nothing installs, and says so" do
        allow(formula).to receive(:disabled?).and_return(true)

        expect { command.run }
          .to output(/0 of 0 bottles have a valid attestation\n.*\n1 formulae are disabled and were not checked\./m)
          .to_stdout
      end

      it "refuses a tap that is not installed and so has no bottles to report on" do
        allow(tap).to receive(:installed?).and_return(false)

        expect { command.run }.to raise_error(TapUnavailableError)
      end

      it "reads the formulae from the tap, as the JSON API has only this system's bottle of each" do
        allow(Formulary).to receive(:factory) { formula if Homebrew::EnvConfig.no_install_from_api? }

        expect { command.run }.to output(/1 of 1 bottles have a valid attestation/).to_stdout
      end

      it "removes the manifests that it fetched, as every cache lookup lists the cache", :aggregate_failures do
        allow(manifest).to receive(:downloaded_and_valid?).and_return(false, true)
        expect(manifest).to receive(:clear_cache)

        expect { command.run }.to output(/Fetched 1 manifests/).to_stdout
      end

      it "prints the report as JSON with `--json`" do
        allow(args).to receive(:json?).and_return(true)

        expect { command.run }
          .to output(/"bottles": 1,\s+"verified": 1,\s+"unattested": \[\],\s+"failures": {}/).to_stdout
      end

      it "accepts a homebrew/core bottle whose manifest the JSON API names" do
        stub_core_api(bottle_checksum: "a" * 64, bottle_manifest_checksum: "b" * 64)

        expect { command.run }.not_to output.to_stderr
      end

      it "fails when the JSON API names another manifest than the registry lists for a bottle" do
        stub_core_api(bottle_checksum: "a" * 64, bottle_manifest_checksum: "c" * 64)

        expect { command.run }
          .to output(/The JSON API for arm64_linux names another bottle or manifest for fformula-name/).to_stderr
      end

      # Nothing but a disabled formula is left out, so the API has to have every bottle that the tap does.
      test_each_hash({ "names another bottle than the tap has" => "d" * 64, "does not have" => nil }) do
        |difference, bottle_checksum|
        it "fails for a bottle that the JSON API #{difference}" do
          stub_core_api(bottle_checksum:, bottle_manifest_checksum: "b" * 64)

          expect { command.run }
            .to output(/The JSON API for arm64_linux names another bottle or manifest for fformula-name/).to_stderr
        end
      end

      it "fails for a formula with only an `all:` bottle that the JSON API does not have" do
        allow(bottle).to receive(:tag).and_return(Utils::Bottles::Tag.from_symbol(:all))
        stub_core_api(bottle_checksum: nil, bottle_manifest_checksum: nil)

        expect { command.run }
          .to output(/The JSON API for arm64_linux names another bottle or manifest for fformula-name/).to_stderr
      end

      it "reports a bottle whose manifest could not be fetched once and not as differing from the JSON API too" do
        stub_core_api(bottle_checksum: "a" * 64, bottle_manifest_checksum: "b" * 64)
        allow(manifest).to receive_messages(downloaded_and_valid?: false, clear_cache: nil)

        expect { command.run }.not_to output(/The JSON API for arm64_linux names another/).to_stderr
      end

      it "refuses a JSON API that was generated from another revision of the tap before it fetches anything" do
        stub_core_api(bottle_checksum: "a" * 64, bottle_manifest_checksum: "b" * 64, api_revision: "d4e5f6")
        allow(Homebrew::DownloadQueue).to receive(:new).and_raise("It fetches nothing that it cannot compare.")

        expect { command.run }
          .to raise_error(SystemExit).and output(/was generated from thirdparty.tap d4e5f6/).to_stderr
      end
    end
  end

  it "refuses to compare API bottles with a different checkout" do
    tap = CoreTap.instance
    allow(tap).to receive(:git_head).and_return("old")
    allow(Homebrew::API::Internal).to receive(:formula_tap_git_head).and_return("new")
    expect { command.check_api_revision(tap) }.to raise_error(SystemExit)
  end
end
