# typed: strict
# frozen_string_literal: true

require "os/mac/ffi/xattr"

RSpec.describe MacOS::FFI, :needs_macos do
  describe ".list_xattrs" do
    it "raises the system error for a file that does not exist" do
      missing_file = (mktmpdir/"missing").to_s

      expect { described_class.list_xattrs(missing_file) }
        .to raise_error(Errno::ENOENT, /listxattr for #{Regexp.escape(missing_file)}/)
    end
  end

  describe ".get_xattr" do
    it "names the attribute in the system error when it is not set" do
      file = mktmpdir/"file"
      FileUtils.touch file

      expect { described_class.get_xattr(file.to_s, "com.homebrew.test.missing") }
        .to raise_error(SystemCallError, /Attribute not found - getxattr for com\.homebrew\.test\.missing/)
    end
  end

  describe ".copy_xattrs" do
    context "with source extended attributes" do
      sig { returns(Pathname) }
      let(:tmpdir) { mktmpdir }

      sig { returns(Pathname) }
      def destination = tmpdir/"destination"

      before do
        source = tmpdir/"source"
        destination
        source.write("source")
        destination.write("destination")

        described_class.set_xattr(source.to_s, "com.homebrew.test.source", "source")
        described_class.set_xattr(destination.to_s, "com.homebrew.test.destination", "destination")

        described_class.copy_xattrs(source.to_s, destination.to_s)
      end

      it "replaces destination extended attributes", :aggregate_failures do
        destination_xattrs = described_class.list_xattrs(destination.to_s)
        expect(destination_xattrs).to include("com.homebrew.test.source")
        expect(destination_xattrs).not_to include("com.homebrew.test.destination")
        expect(described_class.get_xattr(destination.to_s, "com.homebrew.test.source")).to eq("source")
      end
    end

    context "with different source and destination Finder tags" do
      sig { returns(Pathname) }
      let(:tmpdir) { mktmpdir }

      sig { returns(Pathname) }
      def source = tmpdir/"source"

      sig { returns(Pathname) }
      def destination = tmpdir/"destination"

      sig { returns(String) }
      def red_work_tag = "Work\n6"

      before do
        source.write("source")
        destination.write("destination")
        described_class.set_xattr(source.to_s, MacOS::FFI::FINDER_TAGS_XATTR, "Vendor\n4")
        described_class.set_xattr(destination.to_s, MacOS::FFI::FINDER_TAGS_XATTR, red_work_tag)
      end

      it "keeps the destination Finder tags" do
        described_class.copy_xattrs(source.to_s, destination.to_s)
        expect(described_class.get_xattr(destination.to_s, MacOS::FFI::FINDER_TAGS_XATTR)).to eq(red_work_tag)
      end
    end
  end
end
