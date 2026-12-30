# typed: strict
# frozen_string_literal: true

RSpec.describe Cask::Artifact::Mdimporter, :cask do
  sig { returns(Cask::Artifact::Mdimporter) }
  subject(:artifact) { described_class.new(Cask::CaskLoader.from_path(cask_path("basic-cask")), "Fancy.mdimporter") }

  describe "::english_name" do
    it "describes the artifact as a Spotlight metadata importer" do
      expect(described_class.english_name).to eq("Spotlight metadata importer")
    end
  end

  describe "#install_phase", :needs_macos do
    it "moves the importer and registers it with Spotlight", :aggregate_failures do
      command = class_double(SystemCommand)
      FileUtils.touch artifact.source.tap { |source| source.dirname.mkpath }
      expect(command).to receive(:run!).with("/usr/bin/mdimport", args: ["-r", artifact.target])

      artifact.install_phase(command:)

      expect(artifact.target).to be_a_file
    end
  end
end
