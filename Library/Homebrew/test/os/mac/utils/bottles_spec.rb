# typed: strict
# frozen_string_literal: true

require "utils/bottles"

RSpec.describe Utils::Bottles::Collector, :needs_macos do
  sig { returns(Utils::Bottles::Collector) }
  subject(:collector) { described_class.new }

  describe "#specification_for" do
    it "does not use a Linux bottle as an older macOS bottle" do
      collector.add(Utils::Bottles::Tag.from_symbol(:x86_64_linux), checksum: Checksum.new("checksum"),
                                                                    cellar:   "cellar")

      expect(collector.specification_for(Utils::Bottles::Tag.from_symbol(:sonoma))).to be_nil
    end
  end
end
