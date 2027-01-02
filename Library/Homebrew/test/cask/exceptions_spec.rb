# typed: strict
# frozen_string_literal: true

require "cask/exceptions"

RSpec.describe Cask::CaskError do
  describe Cask::MultipleCaskErrors do
    it "lists the message of each error" do
      errors = [Cask::CaskUnspecifiedError.new, Cask::CaskNotInstalledError.new("missing")]

      expect(described_class.new(errors).to_s).to eq <<~EOS
        Problems with multiple casks:
        This command requires a Cask token.
        Cask 'missing' is not installed.
      EOS
    end
  end

  describe Cask::CaskCannotBeInstalledError do
    it "says what has happened to the cask" do
      expect(described_class.new("token", "disabled!").to_s).to eq("Cask 'token' has been disabled!")
    end
  end

  describe Cask::TapCaskUnavailableError do
    it "suggests `--force` for homebrew/cask" do
      allow(CoreCaskTap.instance).to receive(:installed?).and_return(false)

      expect(described_class.new(CoreCaskTap.instance, "foo").to_s).to end_with("\n  brew tap --force homebrew/cask")
    end
  end

  describe Cask::CaskAlreadyCreatedError do
    it "suggests editing the existing cask" do
      expect(described_class.new("token").to_s)
        .to eq("Cask 'token' already exists. Run #{Formatter.identifier("brew edit --cask token")} to edit it.")
    end
  end

  describe Cask::CaskSelfReferencingDependencyError do
    it "names the cask that depends on itself" do
      expect(described_class.new("token").to_s).to eq("Cask 'token' depends on itself.")
    end
  end

  test_each_hash({
    Cask::CaskQuarantinePropagationError => "Failed to quarantine one or more files within /Applications/Token.app.",
    Cask::CaskQuarantineReleaseError     => "Failed to release /Applications/Token.app from quarantine.",
  }) do |error_class, summary|
    context "with #{error_class}" do
      it "summarises the failure and adds any reason on its own line" do
        aggregate_failures do
          expect(error_class.new("/Applications/Token.app", "").to_s).to eq(summary)
          expect(error_class.new("/Applications/Token.app", "xattr failed").to_s)
            .to eq("#{summary} Here's the reason:\n#{Formatter.error("xattr failed")}\n")
        end
      end
    end
  end
end
