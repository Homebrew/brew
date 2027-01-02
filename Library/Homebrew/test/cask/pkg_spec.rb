# typed: true
# frozen_string_literal: true

RSpec.describe Cask::Pkg, :cask do
  describe "::all_matching" do
    it "returns a pkg for every receipt that pkgutil lists" do
      command = class_double(SystemCommand)
      allow(command).to receive(:run)
        .with("/usr/sbin/pkgutil", args: ["--pkgs=my\\.fancy\\..*"])
        .and_return(instance_double(SystemCommand::Result, stdout: "my.fancy.main\nmy.fancy.agent\n"))

      expect(described_class.all_matching("my\\.fancy\\..*", command).map(&:package_id))
        .to eq(%w[my.fancy.main my.fancy.agent])
    end
  end

  describe "#pkgutil_bom_all" do
    it "lists the installed paths under the install location, except undeletable ones" do
      command = class_double(SystemCommand)
      allow(command).to receive(:run!)
        .with("/usr/sbin/pkgutil", args: ["--pkg-info-plist", "my.fake.pkg"])
        .and_return(instance_double(SystemCommand::Result, plist: { "volume" => "/", "install-location" => "" }))
      allow(command).to receive(:run!)
        .with("/usr/sbin/pkgutil", args: ["--files", "my.fake.pkg"])
        .and_return(instance_double(SystemCommand::Result, stdout: "Library/Fonts\nopt/fancy/bin/fancy\n"))

      expect(described_class.new("my.fake.pkg", command).pkgutil_bom_all).to eq([Pathname("/opt/fancy/bin/fancy")])
    end
  end

  describe "#uninstall" do
    subject(:fake_system_command) { NeverSudoSystemCommand }

    let(:empty_response) do
      instance_double(
        SystemCommand::Result,
        stdout: "",
        plist:  { "volume" => "/", "install-location" => "", "paths" => {} },
      )
    end
    let(:pkg) { described_class.new("my.fake.pkg", fake_system_command) }

    context "with a package receipt" do
      subject(:root_dir) { mktmpdir }

      let!(:some_files) { Array.new(3) { |i| root_dir/"plain_file#{i}" } }

      let!(:some_specials) { Array.new(3) { |i| root_dir/"special_file#{i}" } }

      let!(:some_dirs) { Array.new(3) { |i| (root_dir/"dir#{i}").tap(&:mkpath) } }

      before do
        FileUtils.touch(some_files + some_specials)

        allow(pkg).to receive_messages(pkgutil_bom_files: some_files, pkgutil_bom_specials: some_specials,
                                       pkgutil_bom_dirs: some_dirs, root: root_dir)

        allow(pkg).to receive(:forget)
      end

      after { FileUtils.rm_rf(root_dir) if root_dir }

      it "removes referenced files and directories", :aggregate_failures do
        pkg.uninstall

        (some_files + some_specials + some_dirs).each { |path| expect(path).not_to exist }
        expect(root_dir).not_to exist
      end
    end

    describe "pkgutil" do
      before do
        allow(fake_system_command).to receive(:run!)
          .with("/usr/sbin/pkgutil", args: ["--pkg-info-plist", "my.fake.pkg"])
          .and_return(empty_response)
      end

      it "forgets the pkg", :aggregate_failures do
        expect(fake_system_command)
          .to receive(:run!).with("/usr/sbin/pkgutil", args: ["--files", "my.fake.pkg"]).and_return(empty_response)

        expect(fake_system_command).to receive(:run!)
          .with("/usr/sbin/pkgutil", args: ["--forget", "my.fake.pkg"], sudo: true, sudo_as_root: true)

        pkg.uninstall
      end
    end

    context "with a broken and an intact symlink" do
      subject(:fake_root) { mktmpdir }

      let(:fake_dir) { mktmpdir }

      let(:intact_symlink) do
        fake_file = write_test_file(fake_dir/"ima_file", "")
        fake_dir.join("intact_symlink").tap { |path| path.make_symlink(fake_file) }
      end

      let(:broken_symlink) { fake_dir.join("broken_symlink").tap { |path| path.make_symlink("im_nota_file") } }

      before do
        intact_symlink
        broken_symlink
        allow(pkg).to receive_messages(pkgutil_bom_specials: [], pkgutil_bom_files: [], pkgutil_bom_dirs: [fake_dir],
                                       root: fake_root)
        allow(pkg).to receive(:forget)

        pkg.uninstall
      end

      it "removes only the broken symlink", :aggregate_failures do
        expect(intact_symlink).to exist
        expect(broken_symlink).not_to be_a_symlink
        expect(fake_dir).to exist
        expect(fake_root).not_to exist
      end
    end

    context "with an inaccessible package directory" do
      subject(:result) { instance_double(SystemCommand::Result, stdout: "") }

      let(:fake_dir) { mktmpdir }

      let!(:fake_file) { fake_dir.join("ima_unrelated_file").tap { |path| FileUtils.touch(path) } }

      let(:remove_options) do
        {
          args:         ["-0", "--", a_string_including("rmdir")],
          input:        [fake_dir].join("\0"),
          sudo:         true,
          sudo_as_root: true,
        }
      end

      after { fake_dir.chmod(0777) }

      before do
        fake_dir.chmod(0000)

        allow(pkg).to receive_messages(pkgutil_bom_specials: [], pkgutil_bom_files: [], pkgutil_bom_dirs: [fake_dir],
                                       root: mktmpdir, forget: nil)

        # This is expected to fail in tests since we don't use `sudo`.
        allow(fake_system_command).to receive(:run!).and_call_original
      end

      it "snags permissions on ornery dirs, but returns them afterwards", :aggregate_failures do
        expect(fake_system_command).to receive(:run!).with("/usr/bin/xargs", **remove_options).and_return(result)
        pkg.uninstall
        expect([fake_dir, fake_dir.stat.mode % 01000]).to match([be_a_directory, 0])
        fake_dir.chmod(0777)
        expect(fake_file).to be_a_file
      end
    end
  end

  describe "#info" do
    def volume = "/"
    def install_location = "tmp"

    subject(:fake_system_command) { class_double(SystemCommand) }

    let(:pkg_files) do
      %w[
        fancy/bin/fancy.exe
        fancy/var/fancy.data
      ]
    end

    let(:pkg_directories) do
      %w[
        fancy
        fancy/bin
        fancy/var
      ]
    end

    let(:pkg_info_plist) do
      entries = (pkg_files + pkg_directories).map { |f| "<key>#{f}</key><dict></dict>" }.join
      <<~XML
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
          <key>install-location</key>
          <string>#{install_location}</string>
          <key>volume</key>
          <string>#{volume}</string>
          <key>paths</key>
          <dict>
            #{entries}
          </dict>
        </dict>
        </plist>
      XML
    end

    let(:pkg) { described_class.new(pkg_id, fake_system_command) }
    let(:result) do
      status = instance_double(Process::Status, exitstatus: 0)
      SystemCommand::Result.new(["/usr/sbin/pkgutil", *args], [[:stdout, pkg_info_plist]], status,
                                secrets: [])
    end

    def args = ["--pkg-info-plist", pkg_id]

    def pkg_id = "my.fancy.package.main"

    it "correctly parses a Property List", :aggregate_failures do
      expect(fake_system_command).to receive(:run!).with("/usr/sbin/pkgutil", args:).and_return(result)

      info = pkg.info

      expect(info["install-location"]).to eq(install_location)
      expect(info["volume"]).to eq(volume)
      expect(info["paths"].keys).to eq(pkg_files + pkg_directories)
    end
  end
end
