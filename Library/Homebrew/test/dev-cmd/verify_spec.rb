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
    let(:named_args) { instance_double(Homebrew::CLI::NamedArgs) }
    let(:formula) do
      tap = Tap.fetch("thirdparty", "tap")
      path = Formulary.find_formula_in_tap("fformula-name", tap)
      Class.new(Formula) do
        url "https://brew.sh/fformula-name-1.0.tar.gz"
      end.new("fformula-name", path, :stable, tap:)
    end
    let(:bottle) do
      instance_double(
        Bottle,
        fetch_tab:                                  nil,
        github_packages_manifest_resource:          nil,
        github_packages_platform_manifest_resource: nil,
        filename:                                   "fformula-name--1.0.#{Homebrew::SimulateSystem.current_arch}.bottle.tar.gz",
      )
    end
    let(:os_arch_combinations) do
      [[Homebrew::SimulateSystem.current_os, Homebrew::SimulateSystem.current_arch]]
    end
    let(:args) do
      object_double(
        command.args,
        deps?:                false,
        named:                named_args,
        os_arch_combinations:,
        bottle_tag:           nil,
        force?:               false,
        json?:                false,
      )
    end

    before do
      allow(command).to receive(:args).and_return(args)
      allow(named_args).to receive(:to_formulae).and_return([formula])
      allow(formula).to receive(:bottle_for_tag).and_return(bottle)
      allow(Homebrew).to receive(:failed=)
    end

    it "reports a bottle whose attestation verifies", :aggregate_failures do
      expect(Homebrew::Attestation).to receive(:check_formula_attestation)
        .with(bottle)
        .and_return({})

      expect { command.run }
        .to output(/has a valid attestation/).to_stdout
    end

    it "prints only JSON to stdout with `--json`", :aggregate_failures do
      allow(args).to receive(:json?).and_return(true)
      expect(Homebrew::Attestation).to receive(:check_formula_attestation).with(bottle).and_return({})

      expect { command.run }.to output("[{}]\n").to_stdout
    end

    it "marks the command as failed for unsupported taps", :aggregate_failures do
      expect(Homebrew::Attestation).to receive(:check_formula_attestation)
        .with(bottle)
        .and_raise(Homebrew::Attestation::UnsupportedTapError, "tap cannot be attested safely")
      expect(Homebrew).to receive(:failed=).with(true)

      expect { command.run }
        .to output(/tap cannot be attested safely/).to_stderr
    end

    it "fetches the manifest holding the bottle's attestation before verifying it", :aggregate_failures do
      manifest = instance_double(Resource::BottleManifest, downloaded_and_valid?: false)
      allow(bottle).to receive(:github_packages_platform_manifest_resource).and_return(manifest)
      expect(bottle).to receive(:fetch_tab).ordered
      expect(manifest).to receive(:fetch).ordered
      expect(Homebrew::Attestation).to receive(:check_formula_attestation).ordered.and_return({})

      expect { command.run }
        .to output(/has a valid attestation/).to_stdout
    end

    it "verifies for the bottle's checksum in the formula without downloading the bottle", :aggregate_failures do
      allow(Homebrew::Attestation).to receive(:check_formula_attestation).and_return({})
      expect(bottle).not_to receive(:fetch)

      expect { command.run }
        .to output(/has a valid attestation/).to_stdout
    end

    it "fetches cached manifests again with `--force`", :aggregate_failures do
      index = instance_double(Resource::BottleManifest)
      manifest = instance_double(Resource::BottleManifest, downloaded_and_valid?: false)
      allow(args).to receive(:force?).and_return(true)
      allow(bottle).to receive_messages(github_packages_manifest_resource:          index,
                                        github_packages_platform_manifest_resource: manifest)
      allow(Homebrew::Attestation).to receive(:check_formula_attestation).and_return({})
      expect(index).to receive(:clear_cache).ordered
      expect(bottle).to receive(:fetch_tab).ordered
      expect(manifest).to receive(:clear_cache).ordered
      expect(manifest).to receive(:fetch).ordered

      expect { command.run }
        .to output(/has a valid attestation/).to_stdout
    end

    it "reports a bottle whose manifest cannot be fetched and carries on" do
      allow(bottle).to receive(:fetch_tab)
        .and_raise(Resource::BottleManifest::Error, "Couldn't find manifest matching bottle checksum.")

      expect { command.run }
        .to output(/Failed to verify .*Couldn't find manifest matching bottle checksum\./m).to_stderr
    end
  end
end
