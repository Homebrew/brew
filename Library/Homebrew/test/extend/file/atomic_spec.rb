# typed: strict
# frozen_string_literal: true

require "extend/file/atomic"

RSpec.describe File do
  describe "::atomic_write" do
    it "writes a new file when the default permissions cannot be probed" do
      file = mktmpdir/"file"
      allow(FileUtils).to receive(:touch).and_raise(Errno::ENOENT)

      described_class.atomic_write(file) { |temp_file| temp_file.write("content") }

      expect(file.read).to eq("content")
    end
  end
end
