# typed: strict
# frozen_string_literal: true

require "os/mac/ffi/foundation"

RSpec.describe MacOS::FFI::Foundation, :needs_macos do
  describe ".trash_item" do
    sig { returns(Pathname) }
    let(:path) { write_test_file(mktmpdir/"homebrew-trash-ffi-test", "trash") }

    it "moves a file to the user's Trash", :aggregate_failures do
      trashed_path = described_class.trash_item(path.to_s) || raise("Failed to trash #{path}")
      expect(Pathname(trashed_path)).to exist
      expect(path).not_to exist
    ensure
      FileUtils.rm_rf(trashed_path) if trashed_path
    end
  end

  describe ".trash_paths" do
    it "separates the trashed paths from those that could not be trashed" do
      allow(described_class).to receive(:trash_item).with("/tmp/trashable").and_return("/Trash/trashable")
      allow(described_class).to receive(:trash_item).with("/tmp/untrashable").and_return(nil)
      allow(described_class).to receive(:trash_item).with("/tmp/failing").and_raise("trash error")

      expect(described_class.trash_paths(["/tmp/trashable", "/tmp/untrashable", "/tmp/failing"]))
        .to eq([["/Trash/trashable"], ["/tmp/untrashable", "/tmp/failing"]])
    end
  end
end
