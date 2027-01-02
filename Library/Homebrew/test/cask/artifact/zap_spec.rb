# typed: true
# frozen_string_literal: true

require_relative "shared_examples/uninstall_zap"

RSpec.describe Cask::Artifact::Zap, :cask do
  describe "::from_args" do
    let(:cask) { Cask::Cask.new("zap-not-required") }

    it "serialises `:not_required` as an empty stanza that older versions can load" do
      expect(described_class.from_args(cask, :not_required).to_args).to be_empty
    end

    it "rejects `:not_required` with directives" do
      expect { described_class.from_args(cask, :not_required, trash: "~/Library/Foo") }
        .to raise_error(Cask::CaskInvalidError, /:not_required/)
    end
  end

  describe "directive dispatch" do
    include_examples "uninstall/zap directive dispatch"
  end

  describe "directive dispatch when using :rmdir" do
    subject(:artifact) { Cask::CaskLoader.from_path(cask_path("with-zap-rmdir")).artifacts.find { |a| a.is_a?(described_class) } }

    let(:fake_system_command) { NeverSudoSystemCommand }
    let(:empty_directory) { Pathname.new("#{TEST_TMPDIR}/empty_directory_path") }
    let(:empty_directory_tree) { empty_directory.join("nested", "empty_directory_path") }
    let(:ds_store) { empty_directory.join(".DS_Store") }

    before do
      empty_directory_tree.mkpath
      FileUtils.touch ds_store
    end

    after do
      FileUtils.rm_rf empty_directory
    end

    it "is supported", :aggregate_failures, :every_os do
      expect(empty_directory_tree).to exist
      expect(ds_store).to exist

      described_class.dispatch_directives([artifact], command: fake_system_command, deferred: true)

      expect(ds_store).not_to exist
      expect(empty_directory).not_to exist
    end

    context "when the directory is a symlink" do
      let(:target) { Pathname.new("#{TEST_TMPDIR}/rmdir_symlink_target") }

      before do
        FileUtils.rm_rf empty_directory
        target.join("nested").mkpath
        FileUtils.ln_s target, empty_directory
      end

      after { FileUtils.rm_rf target }

      it "leaves the link and its target alone", :aggregate_failures do
        expect do
          described_class.dispatch_directives([artifact], command: fake_system_command, deferred: true)
        end.not_to raise_error

        expect(empty_directory).to be_a_symlink
        expect(target.join("nested")).to be_a_directory
      end
    end

    it "leaves directories that are no longer empty by the time they are removed", :aggregate_failures do
      allow(Cask::Utils).to receive(:gain_permissions_rmdir).and_raise(Errno::ENOTEMPTY)

      described_class.dispatch_directives([artifact], command: fake_system_command, deferred: true)

      expect(ds_store).not_to exist
      expect(empty_directory_tree).to exist
    end

    context "when a directory cannot be read" do
      let(:unreadable_directory) { empty_directory/"nested" }

      def stub_listing(listing)
        allow(fake_system_command).to receive(:run!).and_call_original
        allow(fake_system_command).to receive(:run!)
          .with("/bin/ls", args: ["-A", "-F", "--", unreadable_directory], sudo: true, print_stderr: false)
          .and_return(instance_double(SystemCommand::Result, stdout: listing))
      end

      before { unreadable_directory.chmod(0300) }

      after { unreadable_directory.chmod(0700) if unreadable_directory.exist? }

      it "lists it with elevated permissions if needed and removes it when empty" do
        stub_listing("empty_directory_path/\n")

        described_class.dispatch_directives([artifact], command: fake_system_command, deferred: true)

        expect(empty_directory).not_to exist
      end

      it "keeps it when the listing shows files" do
        stub_listing("empty_directory_path/\nnotes.txt\n")

        described_class.dispatch_directives([artifact], command: fake_system_command, deferred: true)

        expect(empty_directory_tree).to exist
      end
    end
  end

  describe "directive dispatch when using :trash and a file cannot be trashed" do
    it "asks for it to be trashed manually" do
      untrashable = mktmpdir/"untrashable"
      FileUtils.touch untrashable
      artifact = described_class.new(Cask::Cask.new("with-zap-trash"), trash: untrashable.to_s)
      allow(Cask::Utils::Trash).to receive(:trash).with(untrashable, command: NeverSudoSystemCommand)
                                                  .and_return([[], [untrashable.to_s]])

      expect { described_class.dispatch_directives([artifact], command: NeverSudoSystemCommand, deferred: true) }
        .to output(/The following files could not be trashed, please do so manually:\n#{untrashable}\n/).to_stderr
    end
  end
end
