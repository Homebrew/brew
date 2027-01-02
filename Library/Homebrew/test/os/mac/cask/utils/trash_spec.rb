# typed: strict
# frozen_string_literal: true

require "cask/utils/trash"

RSpec.describe Cask::Utils::Trash, :needs_macos do
  describe "::trash" do
    it "reports a path that cannot be trashed even after gaining permissions" do
      path = Pathname("/tmp/example")
      allow(MacOS::FFI::Foundation).to receive(:trash_paths).with([path.to_s]).and_return([[], [path.to_s]])
      allow(Cask::Utils).to receive(:gain_permissions).with(path, ["-R"], SystemCommand).and_yield
      allow(MacOS::FFI::Foundation).to receive(:trash_item).with(path.to_s).and_return(nil)

      expect(described_class.trash(path)).to eq([[], [path.to_s]])
    end
  end
end
