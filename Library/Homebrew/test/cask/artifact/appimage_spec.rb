# typed: true
# frozen_string_literal: true

RSpec.describe Cask::Artifact::AppImage, :cask do
  subject(:artifact) { cask.artifacts.find { |a| a.is_a?(described_class) } }

  let(:install_options) { { adopt: false, force: false, auto_updates: false } }
  let(:cask) { Cask::CaskLoader.from_path(cask_path("with-appimage")) }
  let(:install_phase) { artifact.install_phase(command:, **install_options) }
  let(:uninstall_phase) { artifact.uninstall_phase(command:, force: install_options.fetch(:force)) }
  let(:xdg_data_home) { mktmpdir }

  def command = NeverSudoSystemCommand

  def source_path = cask.staged_path.join("naked.AppImage")
  def target_path = Pathname(cask.config.appimagedir).join("naked.AppImage")

  def desktop_entry = xdg_data_home/"applications/naked.desktop"

  def setup_cask = InstallHelper.install_without_artifacts(cask)

  # Stands in for the AppImage runtime, extracting those of `files` that match the requested pattern.
  def stub_appimage_extraction(files)
    allow(command).to receive(:run).and_call_original
    allow(command).to receive(:run)
      .with(source_path, hash_including(args: ["--appimage-extract", anything])) do |_, args:, chdir:, **|
      extract_root = (chdir/"squashfs-root").tap(&:mkpath)
      files.each { |name, contents| (extract_root/name).write(contents) if File.fnmatch?(args.last, name) }
    end
  end

  before do
    ENV["HOMEBREW_XDG_DATA_HOME"] = xdg_data_home.to_s
    setup_cask
  end

  describe "install_phase" do
    it "moves the real AppImage to appimagedir and back-links from the Caskroom", :aggregate_failures do
      install_phase

      expect(target_path).to be_a_file
      expect(target_path).not_to be_a_symlink
      expect(source_path).to be_a_symlink
      expect(source_path.readlink).to eq(target_path)
    end

    it "makes a non-executable AppImage executable at the target", :aggregate_failures do
      FileUtils.chmod "-x", source_path
      expect(source_path).not_to be_executable

      install_phase

      expect(target_path).to be_executable
    end

    it "makes a read-only AppImage executable through the command", :aggregate_failures do
      FileUtils.chmod 0444, source_path
      allow(command).to receive(:run!).and_call_original

      expect(command).to receive(:run!).with("chmod", args: ["+x", source_path], sudo: nil).and_call_original

      install_phase

      expect(target_path).to be_executable
    end

    it "installs the embedded desktop entry, pointing it at the AppImage and its icon", :aggregate_failures do
      install_phase

      expect((cask.staged_path/"naked.desktop").readlink).to eq(desktop_entry)
      expect(cask.staged_path/"naked.png").to be_a_file
      expect(desktop_entry.read).to eq <<~EOS
        [Desktop Entry]
        Type=Application
        Name=Naked
        Exec=env DESKTOPINTEGRATION=1 #{target_path} --flag %U
        TryExec=#{target_path}
        Icon=#{cask.staged_path}/naked.png
        MimeType=x-scheme-handler/naked;
        Actions=new;

        [Desktop Action new]
        Name=New
        Exec=env DESKTOPINTEGRATION=1 #{target_path} --new
      EOS
    end

    describe "when the desktop entry has MIME types" do
      def desktop_entry_dir = xdg_data_home/"applications"
      def update_desktop_database = Pathname("/usr/bin/update-desktop-database")

      before do
        desktop_entry_dir.mkpath
        (desktop_entry_dir/"mimeinfo.cache").write("[MIME Cache]\n")
        allow(artifact).to receive(:which).with("update-desktop-database").and_return(update_desktop_database)
        allow(command).to receive(:run).and_call_original
      end

      it "rebuilds an existing mimetype cache" do
        expect(command).to receive(:run).with(update_desktop_database, args: [desktop_entry_dir], print_stderr: false)
        install_phase
      end
    end

    describe "when the AppImage has several root-level `.desktop` files" do
      before { ENV["NAKED_DESKTOP_ENTRIES"] = "multiple" }

      it "installs only those that are desktop entries" do
        install_phase

        expect((xdg_data_home/"applications").children.map do |path|
          path.basename.to_s
        end).to contain_exactly("naked.desktop.desktop", "naked-tools.desktop")
      end
    end

    describe "when the desktop entry's icon is not at the root of the AppImage" do
      before { ENV["NAKED_ICON"] = "missing" }

      it "uses the AppImage's extensionless `.DirIcon`, typed by its contents" do
        install_phase

        expect((cask.staged_path/"naked.png").binread).to eq("\x89PNG\r\n".b)
      end
    end

    test_each_hash({
      ".svg" => "<?xml version=\"1.0\"?>\n<svg xmlns=\"http://www.w3.org/2000/svg\"/>\n",
      ".xpm" => "/* XPM */\nstatic char *icon[] = {};\n",
    }) do |extension, contents|
      describe "when the only icon is an extensionless `.DirIcon` with #{extension} contents" do
        before do
          desktop_entry_contents = "[Desktop Entry]\nName=Naked\nExec=AppRun\nIcon=missing\n"
          stub_appimage_extraction("naked.desktop" => desktop_entry_contents, ".DirIcon" => contents)
        end

        it "installs it with the #{extension} extension" do
          install_phase

          expect((cask.staged_path/"naked#{extension}").read).to eq(contents)
        end
      end
    end

    describe "when a desktop entry has a malformed `Exec`" do
      before do
        stub_appimage_extraction("naked.desktop" => "[Desktop Entry]\nName=Naked\nExec=AppRun \"unterminated\n")
      end

      it "installs the AppImage without that desktop entry", :aggregate_failures do
        install_phase

        expect(target_path).to be_a_file
        expect(xdg_data_home/"applications").not_to exist
      end
    end

    describe "when the desktop entries cannot be extracted" do
      before do
        allow(command).to receive(:run).and_call_original
        allow(command).to receive(:run)
          .with(source_path, hash_including(args: ["--appimage-extract", "*.desktop"]))
          .and_raise(Errno::ENOEXEC)
      end

      it "installs the AppImage without desktop entries", :aggregate_failures do
        install_phase

        expect(target_path).to be_a_file
        expect(xdg_data_home/"applications").not_to exist
      end
    end

    describe "when a self-updater replaces the target in place" do
      it "keeps the Caskroom back-link valid and pointing at the new contents", :aggregate_failures do
        install_phase

        replacement = "#!/bin/sh\necho \"AppImage v2\"\n"
        File.write(target_path, replacement)

        expect(source_path).to be_a_symlink
        expect(source_path.readlink).to exist
        expect(File.read(source_path)).to eq(replacement)
      end
    end
  end

  describe "install_phase when a desktop entry already exists" do
    before do
      desktop_entry.dirname.mkpath
      desktop_entry.write("[Desktop Entry]\n")
    end

    it "refuses to overwrite it before moving the AppImage", :aggregate_failures do
      expect { install_phase }.to raise_error(Cask::CaskError, /already a desktop entry/)
      expect(target_path).not_to exist
    end

    describe "given the force option" do
      let(:install_options) { super().merge(force: true) }

      it "overwrites it" do
        install_phase

        expect(desktop_entry.read).to include("Name=Naked")
      end
    end

    describe "with the force option and a link from another cask" do
      let(:install_options) { super().merge(force: true) }

      def other_desktop_entry_link = Cask::Caskroom.path/"other-cask/1.0/naked.desktop"

      before do
        other_desktop_entry_link.dirname.mkpath
        FileUtils.ln_s desktop_entry, other_desktop_entry_link
      end

      it "takes it over from that cask" do
        install_phase

        expect(other_desktop_entry_link).not_to be_a_symlink
      end
    end

    describe "during an upgrade" do
      let(:install_phase) { artifact.install_phase(command:, predecessor: cask) }

      it "overwrites it" do
        install_phase

        expect(desktop_entry.read).to include("Name=Naked")
      end
    end
  end

  describe "install_phase with the adopt option" do
    let(:install_options) { super().merge(adopt: true) }

    before do
      target_path.dirname.mkpath
      FileUtils.cp source_path, target_path
    end

    it "adopts an identical existing AppImage without auto_updates" do
      install_phase

      expect([target_path, source_path]).to match([be_a_file, be_a_symlink])
    end

    describe "when the cask auto_updates" do
      let(:install_options) { super().merge(auto_updates: true) }

      before do
        File.write(target_path, "#!/bin/sh\necho \"AppImage v2\"\n")
      end

      it "adopts the existing AppImage without comparing contents" do
        install_phase

        expect([target_path, source_path]).to match([be_a_file, be_a_symlink])
      end
    end
  end

  describe "uninstall_phase" do
    it "removes the target AppImage", :aggregate_failures do
      install_phase

      expect(target_path).to exist

      uninstall_phase

      expect(target_path).not_to exist
    end

    describe "when the removed desktop entry has MIME types" do
      def update_desktop_database = Pathname("/usr/bin/update-desktop-database")

      before do
        install_phase
        allow(artifact).to receive(:which).with("update-desktop-database").and_return(update_desktop_database)
        allow(command).to receive(:run).and_call_original
      end

      it "rebuilds an existing mimetype cache" do
        (desktop_entry.dirname/"mimeinfo.cache").write("[MIME Cache]\n")

        expect(command).to receive(:run)
          .with(update_desktop_database, args: [desktop_entry.dirname], print_stderr: false)
        uninstall_phase
      end

      it "doesn't create a mimetype cache" do
        expect(command).not_to receive(:run).with(update_desktop_database, anything)
        uninstall_phase
      end
    end

    it "removes every linked desktop entry" do
      ENV["NAKED_DESKTOP_ENTRIES"] = "multiple"
      install_phase
      uninstall_phase

      expect((xdg_data_home/"applications").children).to be_empty
    end
  end

  describe "uninstall_phase migrating from the old Symlinked layout" do
    before do
      # Recreate the pre-inversion on-disk state: a real file in the
      # versioned Caskroom source and a symlink at the target pointing back.
      target_path.dirname.mkpath
      FileUtils.ln_sf source_path, target_path
    end

    it "removes both the target symlink and the Caskroom file without raising", :aggregate_failures do
      expect(source_path).to be_a_file
      expect(target_path).to be_a_symlink

      expect { uninstall_phase }.not_to raise_error

      expect(target_path).not_to exist
      expect(source_path).not_to exist
    end

    it "removes the dangling target without raising when a self-updater already deleted the versioned source",
       :aggregate_failures do
      # The exact breakage this stanza fixes: `source` is gone and the
      # `target` symlink is left dangling.
      source_path.delete

      expect(target_path).to be_a_symlink
      expect(target_path).not_to exist
      expect(source_path).not_to exist

      expect { uninstall_phase }.not_to raise_error

      expect(target_path).not_to be_a_symlink
      expect(target_path).not_to exist
    end

    describe "during an upgrade" do
      let(:uninstall_phase) do
        artifact.uninstall_phase(command:, force: install_options.fetch(:force), upgrade: true)
      end

      it "removes the target symlink but preserves the source for the backup", :aggregate_failures do
        expect(source_path).to be_a_file
        expect(target_path).to be_a_symlink

        expect { uninstall_phase }.not_to raise_error

        expect(target_path).not_to exist
        expect(source_path).to be_a_file
      end
    end
  end

  describe "summary" do
    it "returns the correct english_description" do
      expect(artifact.class.english_description).to eq("App Images")
    end

    describe "AppImage is missing" do
      def setup_cask; end

      it "returns a warning and the supposed path to the AppImage" do
        expect(artifact.summarize_installed).to match(/.*Missing App Image.*: #{target_path}/)
      end
    end

    describe "AppImage is correctly installed" do
      it "returns the path to the AppImage" do
        install_phase

        expect(artifact.summarize_installed).to eq("#{target_path} (#{target_path.abv})")
      end
    end
  end
end
