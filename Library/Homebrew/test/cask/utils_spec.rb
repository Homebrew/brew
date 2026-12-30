# typed: true
# frozen_string_literal: true

RSpec.describe Cask::Utils do
  def command = NeverSudoSystemCommand
  let(:dir) { mktmpdir }
  let(:path) { dir/"a/b/c" }
  let(:link) { dir/"link" }
  let(:file) { dir/"file" }

  describe "::full_disk_access_enabled?" do
    before { ENV["HOME"] = dir.to_s }

    it "is true when the TCC directory can be read" do
      (dir/"Library/Application Support/com.apple.TCC").mkpath

      expect(described_class.full_disk_access_enabled?).to be true
    end

    it "is false when the TCC directory cannot be read" do
      expect(described_class.full_disk_access_enabled?).to be false
    end
  end

  describe "::gain_permissions_mkpath" do
    def expect_directory_creation
      expect(path).not_to exist
      described_class.gain_permissions_mkpath(path, command:)
      expect(path).to be_a_directory
      described_class.gain_permissions_mkpath(path, command:)
      expect(path).to be_a_directory
    end

    it "creates a directory" do
      expect_directory_creation
    end

    context "when parent directory is not writable" do
      let(:sudo_command) do
        receive(:run!).exactly(:once).and_wrap_original do |original, *args, **options|
          FileUtils.chmod "+w", dir
          original.call(*args, **options)
          FileUtils.chmod "-w", dir
        end
      end

      before { FileUtils.chmod "-w", dir }

      after { FileUtils.chmod "+w", dir }

      it "creates a directory with `sudo`", :aggregate_failures do
        expect(command).to sudo_command
        expect(dir).not_to be_writable
        expect_directory_creation
        expect(dir).not_to be_writable
      end
    end
  end

  describe "::gain_permissions_remove" do
    def expect_link_removal
      expect(link).to be_a_symlink
      expect(link.readlink).to eq path
      described_class.gain_permissions_remove(link, command:)
      expect(link).not_to exist
    end

    def expect_target_removal
      described_class.gain_permissions_remove(path, command:)
      expect(path).not_to exist
    end

    it "removes a symlink to a file independently" do
      path.dirname.mkpath
      FileUtils.touch path
      FileUtils.ln_s path, link
      expect { expect_link_removal }.not_to change(path, :file?).from(true)
      expect_target_removal
    end

    it "removes a symlink to a directory independently" do
      path.mkpath
      FileUtils.ln_s path, link
      expect { expect_link_removal }.not_to change(path, :directory?).from(true)
      expect_target_removal
    end
  end

  describe "::gain_permissions_rmdir" do
    it "changes the permissions of the symlink, not the directory it points to", :aggregate_failures do
      path.mkpath
      (path/"sub").mkpath
      path.chmod(0500)
      FileUtils.ln_s path, link

      expect { described_class.gain_permissions_rmdir(link, command:) }.to raise_error(Errno::ENOTDIR)

      expect(path.stat.mode & 0777).to eq 0500
      expect(path/"sub").to be_a_directory

      path.chmod(0700)
    end

    it "removes a directory in a read-only parent through the command" do
      path.mkpath
      FileUtils.chmod "-w", path.dirname

      expect(command).to receive(:run!).with("rmdir", args: ["--", path], sudo: nil, print_stderr: false)

      described_class.gain_permissions_rmdir(path, command:)
    ensure
      FileUtils.chmod "+w", path.dirname
    end
  end

  describe "::ownership_problem?" do
    let(:foreign_uid) { Process.euid + 1 }

    it "is false when the path is owned by the current user" do
      FileUtils.touch file

      expect(described_class.ownership_problem?(file, recursive: false)).to be false
    end

    it "is true when the path is owned by another user" do
      FileUtils.touch file
      allow(Process).to receive(:euid).and_return(foreign_uid)

      expect(described_class.ownership_problem?(file, recursive: false)).to be true
    end

    it "stats the symlink itself rather than its target" do
      FileUtils.ln_s dir/"missing", link
      allow(Process).to receive(:euid).and_return(foreign_uid)

      expect(described_class.ownership_problem?(link, recursive: false)).to be true
    end

    it "is false when running as root" do
      FileUtils.touch file
      allow(Process).to receive(:euid).and_return(0)

      expect(described_class.ownership_problem?(file, recursive: false)).to be false
    end

    it "is false when the path does not exist" do
      allow(Process).to receive(:euid).and_return(foreign_uid)

      expect(described_class.ownership_problem?(file, recursive: false)).to be false
    end

    it "is false when the path does not exist and the check is recursive" do
      allow(Process).to receive(:euid).and_return(foreign_uid)

      expect(described_class.ownership_problem?(file, recursive: true)).to be false
    end

    it "is false when a subdirectory cannot be read" do
      path.mkpath
      FileUtils.chmod 0000, path.dirname

      expect(described_class.ownership_problem?(dir, recursive: true)).to be false
    ensure
      FileUtils.chmod 0755, path.dirname
    end
  end

  describe "::gain_permissions" do
    it "gains ownership once when another user owns the path", :aggregate_failures do
      FileUtils.touch file
      current_user = User.current.to_s
      allow(Process).to receive(:euid).and_return(Process.euid + 1)
      allow(command).to receive(:run)

      expect(command).to receive(:run).with("chown", args: ["--", current_user, file], sudo: true).once

      expect { described_class.gain_permissions(file, [], command) { raise Errno::EACCES, file.to_s } }
        .to raise_error(Errno::EACCES)
        .and output(/Using sudo to gain ownership of path '#{Regexp.escape(file.to_s)}'/).to_stdout
    end

    it "does not gain ownership when the current user already owns the path", :aggregate_failures do
      FileUtils.touch file
      allow(command).to receive(:run)
      expect(command).not_to receive(:run).with("chown", any_args)

      expect { described_class.gain_permissions(file, [], command) { raise Errno::EACCES, file.to_s } }
        .to raise_error(Errno::EACCES)
    end

    it "does not follow a symlink given with a trailing slash", :aggregate_failures do
      link.make_symlink(path.tap(&:mkpath))
      allow(command).to receive(:run)
      expect(command).to receive(:run).with("chmod", hash_including(args: ["-h", "--", "u+rwx", link]))

      expect do
        described_class.gain_permissions(Pathname("#{link}/"), ["-R"], command) { raise Errno::EACCES, link.to_s }
      end.to raise_error(Errno::EACCES)
    end
  end
end
