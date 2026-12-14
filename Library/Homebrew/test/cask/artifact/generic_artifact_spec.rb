# typed: true
# frozen_string_literal: true

RSpec.describe Cask::Artifact::Artifact, :cask do
  let(:cask) { Cask::CaskLoader.from_path(cask_path("with-generic-artifact")) }

  let(:install_phase) do
    lambda do
      cask.artifacts.grep(described_class).each do |artifact|
        artifact.install_phase(command: NeverSudoSystemCommand, force: false)
      end
    end
  end

  let(:source_path) { cask.staged_path.join("Caffeine.app") }
  let(:target_path) { Pathname(cask.config.appdir).join("Caffeine.app") }

  before do
    InstallHelper.install_without_artifacts(cask)
  end

  context "without target" do
    it "fails to load", :no_api do
      expect do
        Cask::CaskLoader.load("invalid-generic-artifact-no-target")
      end.to raise_error(Cask::CaskInvalidError, /Generic Artifact.*requires.*target/)
    end
  end

  context "with an unknown key" do
    it "fails to load" do
      expect do
        described_class.from_args(cask, "Caffeine.app", { target: "Caffeine.app", bogus: 1 })
      end.to raise_error(ArgumentError, /Unknown key: :bogus/)
    end
  end

  context "with relative target" do
    it "does not fail to load" do
      expect do
        Cask::CaskLoader.load("generic-artifact-relative-target")
      end.not_to raise_error
    end
  end

  context "with user-relative target" do
    it "does not fail to load" do
      expect do
        Cask::CaskLoader.load("generic-artifact-user-relative-target")
      end.not_to raise_error
    end
  end

  it "moves the artifact to the proper directory" do
    install_phase.call

    expect([target_path, source_path]).to match([be_a_directory, be_a_symlink])
  end

  it "avoids clobbering an existing artifact", :aggregate_failures do
    target_path.mkpath

    expect do
      install_phase.call
    end.to raise_error(Cask::CaskError)

    expect(source_path).to be_a_directory
    expect(target_path).to be_a_directory
    expect(File.identical?(source_path, target_path)).to be false
  end
end
