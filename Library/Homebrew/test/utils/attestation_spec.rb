# typed: true
# frozen_string_literal: true

require "utils/attestation"

RSpec.describe Utils::Attestation do
  describe "::check_attestation" do
    let(:tap) { CoreTap.instance }
    let(:bottle) do
      owner = formula("figlet", tap:) do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/figlet-1.0.tar.gz"
      end
      instance_double(Bottle, name: "figlet", resource: instance_double(Resource, owner:))
    end
    let(:error) { Homebrew::Attestation::MissingAttestationError }
    let(:system_tag) { :arm64_big_sur }

    before do
      allow(Utils::Bottles).to receive(:tag).and_return(Utils::Bottles::Tag.from_symbol(system_tag))
      allow(Homebrew::Attestation).to receive(:check_formula_attestation).and_raise(error, "attestation not found")
    end

    it "installs a bottle that has no attestation without a warning where Homebrew no longer builds bottles" do
      expect { described_class.check_attestation(bottle, quiet: true) }.not_to output.to_stderr
    end

    context "with an attestation that does not verify" do
      let(:error) { Homebrew::Attestation::InvalidAttestationError }

      it "does not install the bottle even where Homebrew no longer builds bottles" do
        expect { described_class.check_attestation(bottle, quiet: true) }
          .to raise_error(CannotInstallFormulaError, /invalid build provenance attestation/)
      end
    end

    context "when Homebrew builds bottles for the system" do
      let(:system_tag) { :arm64_linux }

      it "does not install a bottle that has no attestation" do
        expect { described_class.check_attestation(bottle, quiet: true) }
          .to raise_error(CannotInstallFormulaError, /invalid build provenance attestation/)
      end
    end

    context "with a bottle from a third-party tap, which may not attest its bottles" do
      let(:system_tag) { :arm64_linux }
      let(:tap) { Tap.fetch("thirdparty", "tap") }

      it "installs a bottle that has no attestation without a warning" do
        expect { described_class.check_attestation(bottle, quiet: true) }.not_to output.to_stderr
      end
    end

    context "with a bottle from a tap whose bottles cannot be attested" do
      let(:error) { Homebrew::Attestation::UnsupportedTapError }

      it "installs the bottle without a warning" do
        expect { described_class.check_attestation(bottle, quiet: true) }.not_to output.to_stderr
      end
    end
  end
end
