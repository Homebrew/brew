# typed: true
# frozen_string_literal: true

RSpec.describe Cask::Artifact::App, :cask do
  describe "activate to alternate target" do
    let(:cask) { Cask::CaskLoader.from_path(cask_path("with-alt-target")) }

    let(:install_phase) do
      cask.artifacts.grep(described_class).each do |artifact|
        artifact.install_phase(command: NeverSudoSystemCommand, force: false)
      end
    end
    let(:source_path) { cask.staged_path.join("Caffeine.app") }
    let(:target_path) { Pathname(cask.config.appdir).join("AnotherName.app") }

    context "with an alternate target directory" do
      before { source_path.mkpath }

      it "installs each app in the target directory", :aggregate_failures do
        expect(source_path).to be_a_directory
        expect(target_path).not_to exist

        install_phase

        expect(target_path).to be_a_directory
        expect(source_path).to be_a_symlink
      end
    end

    describe "when app is in a subdirectory" do
      let(:cask) do
        Cask::Cask.new("subdir") do
          url "file://#{TEST_FIXTURE_DIR}/cask/caffeine.zip"
          homepage "https://brew.sh/local-caffeine"
          version "1.2.3"
          sha256 "67cdb8a02803ef37fdbf7e0be205863172e41a561ca446cd84f0d7ab35a99d94"
          app "subdir/Caffeine.app", target: "AnotherName.app"
        end
      end

      it "installs the given apps using the proper target directory" do
        appsubdir = cask.staged_path.join("subdir").tap(&:mkpath)
        (appsubdir/"Caffeine.app").mkpath

        install_phase

        expect([target_path, appsubdir.join("Caffeine.app")]).to match([be_a_directory, be_a_symlink])
      end
    end

    context "with an extra app in the staging directory" do
      before do
        source_path.mkpath
        staged_app_copy = source_path.sub("Caffeine.app", "Caffeine Deluxe.app")
        staged_app_copy.mkpath

        install_phase
      end

      it "only installs the specified apps", :aggregate_failures do
        expect(target_path).to be_a_directory
        expect(source_path).to be_a_symlink

        expect(Pathname(cask.config.appdir).join("Caffeine Deluxe.app")).not_to exist
        expect(cask.staged_path.join("Caffeine Deluxe.app")).to be_a_directory
      end
    end

    context "with an existing app" do
      before do
        source_path.mkpath
        target_path.mkpath
      end

      it "avoids clobbering it during the move", :aggregate_failures do
        expect { install_phase }
          .to raise_error(Cask::CaskError, "It seems there is already an App at '#{target_path}'.")

        expect(source_path).to be_a_directory
        expect(target_path).to be_a_directory
        expect(File.identical?(source_path, target_path)).to be false
      end
    end
  end
end
