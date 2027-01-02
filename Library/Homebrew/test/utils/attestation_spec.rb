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
          .to raise_error(CannotInstallFormulaError, /has no build provenance attestation/)
      end

      it "says to update Homebrew and where to report a bottle that is still rejected" do
        expect { described_class.check_attestation(bottle, quiet: true) }
          .to raise_error(CannotInstallFormulaError, %r{`brew update`.*github\.com/Homebrew/homebrew-core/issues}m)
      end
    end

    context "with a bottle from a third-party tap" do
      let(:tap) { Tap.fetch("thirdparty", "tap") }
      let(:system_tag) { :arm64_linux }

      it "installs a bottle that has no attestation without a warning" do
        expect { described_class.check_attestation(bottle, quiet: true) }.not_to output.to_stderr
      end
    end

    context "with a bottle that has no attestation from a third-party tap that attests" do
      let(:tap) { Tap.fetch("thirdparty", "tap") }

      it "does not install the bottle" do
        allow(tap).to receive(:attestations_required?).and_return(true)

        expect { described_class.check_attestation(bottle, quiet: true) }
          .to raise_error(CannotInstallFormulaError, /no build provenance.*please report it:\n[^\n]*\n\nTo skip/m)
      end
    end

    context "with a bottle from a third-party tap whose attestation does not verify" do
      let(:tap) { Tap.fetch("thirdparty", "tap") }
      let(:error) { Homebrew::Attestation::InvalidAttestationError }

      it "does not install the bottle and says to report it to the tap" do
        expect { described_class.check_attestation(bottle, quiet: true) }
          .to raise_error(CannotInstallFormulaError,
                          %r{invalid build provenance.*github\.com/thirdparty/homebrew-tap/issues}m)
      end
    end

    context "with a bottle from a tap whose bottles cannot have attestations" do
      let(:error) { Homebrew::Attestation::UnsupportedTapError }

      it "installs the bottle without a warning" do
        expect { described_class.check_attestation(bottle, quiet: true) }.not_to output.to_stderr
      end
    end
  end
end
