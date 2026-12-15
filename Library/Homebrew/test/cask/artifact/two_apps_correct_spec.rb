# typed: true
# frozen_string_literal: true

RSpec.describe Cask::Artifact::App, :cask do
  describe "multiple apps" do
    let(:cask) { Cask::CaskLoader.from_path(cask_path("with-two-apps-correct")) }

    let(:install_phase) do
      cask.artifacts.grep(described_class).each do |artifact|
        artifact.install_phase(command: NeverSudoSystemCommand, force: false)
      end
    end

    def source_path_mini = cask.staged_path.join("Caffeine Mini.app")
    def target_path_mini = Pathname(cask.config.appdir).join("Caffeine Mini.app")

    def source_path_pro = cask.staged_path.join("Caffeine Pro.app")
    def target_path_pro = Pathname(cask.config.appdir).join("Caffeine Pro.app")

    before do
      InstallHelper.install_without_artifacts(cask)
    end

    it "installs both apps using the proper target directory", :aggregate_failures do
      install_phase

      expect(target_path_mini).to be_a_directory
      expect(source_path_mini).to be_a_symlink

      expect(target_path_pro).to be_a_directory
      expect(source_path_pro).to be_a_symlink
    end

    describe "when apps are in a subdirectory" do
      let(:cask) { Cask::CaskLoader.from_path(cask_path("with-two-apps-subdir")) }

      def source_path_mini = cask.staged_path.join("Caffeines", "Caffeine Mini.app")
      def source_path_pro = cask.staged_path.join("Caffeines", "Caffeine Pro.app")

      it "installs both apps using the proper target directory", :aggregate_failures do
        install_phase

        expect(target_path_mini).to be_a_directory
        expect(source_path_mini).to be_a_symlink

        expect(target_path_pro).to be_a_directory
        expect(source_path_pro).to be_a_symlink
      end
    end

    context "with an extra app in the staging directory" do
      before do
        FileUtils.cp_r source_path_mini, source_path_mini.sub("Caffeine Mini.app", "Caffeine Deluxe.app")

        install_phase
      end

      it "only installs the specified apps", :aggregate_failures do
        expect(target_path_mini).to be_a_directory
        expect(source_path_mini).to be_a_symlink

        expect(Pathname(cask.config.appdir).join("Caffeine Deluxe.app")).not_to exist
        expect(cask.staged_path.join("Caffeine Deluxe.app")).to exist
      end
    end

    describe "avoids clobbering an existing app" do
      def app_conflict(path)
        raise_error(Cask::CaskError, "It seems there is already an App at '#{path}'.")
      end

      it "when the first app of two already exists", :aggregate_failures do
        target_path_mini.mkpath
        expect { install_phase }.to app_conflict(target_path_mini)
          .and output("").to_stdout
        expect([source_path_mini, target_path_mini]).to all(be_a_directory)
        expect(File.identical?(source_path_mini, target_path_mini)).to be false
      end

      it "when the second app of two already exists", :aggregate_failures do
        target_path_pro.mkpath
        expect { install_phase }.to app_conflict(target_path_pro)
          .and output("==> Moving App 'Caffeine Mini.app' to '#{target_path_mini}'\n").to_stdout
        expect([source_path_pro, target_path_pro]).to all(be_a_directory)
        expect(File.identical?(source_path_pro, target_path_pro)).to be false
      end
    end
  end
end
