# typed: strict
# frozen_string_literal: true

require "metafiles"

RSpec.describe Metafiles do
  describe "::list?" do
    it "lists files that are not metadata" do
      expect(described_class.list?("foo.c")).to be true
    end

    it "does not list metadata files or files Homebrew and macOS create", :aggregate_failures do
      expect(described_class.list?("README.md")).to be false
      expect(described_class.list?("LICENSE-MIT")).to be false
      expect(described_class.list?("INSTALL_RECEIPT.json")).to be false
      expect(described_class.list?(".DS_Store")).to be false
    end
  end
end
