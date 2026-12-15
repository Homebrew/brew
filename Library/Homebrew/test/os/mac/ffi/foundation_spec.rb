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
end
