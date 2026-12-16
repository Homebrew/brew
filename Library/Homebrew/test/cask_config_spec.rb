# typed: strict
# frozen_string_literal: true

require "cask/config"

RSpec.describe Cask::Config do
  describe "#languages" do
    it "uses the current operating system language provider" do
      provider = OS::Mac if OS.mac?
      provider = OS::Linux if OS.linux?
      allow(provider).to receive(:languages).and_return(["en-US"]) if provider

      expect(described_class.new.languages).to eq(provider ? ["en-US"] : [])
    end
  end
end
