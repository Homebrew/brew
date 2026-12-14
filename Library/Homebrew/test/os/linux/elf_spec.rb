# typed: strict
# frozen_string_literal: true

RSpec.describe OS::Linux::Elf do
  describe "::expand_elf_dst" do
    test_each_hash({
      "$ORIGIN/../lib"                => "/opt/homebrew/bin/../lib",
      "${ORIGIN}/../lib"              => "/opt/homebrew/bin/../lib",
      "${ORIGIN}new/../lib"           => "/opt/homebrew/binnew/../lib",
      "${ORIGIN}/../..$ORIGIN/../lib" => "/opt/homebrew/bin/../../opt/homebrew/bin/../lib",
    }) do |input, expected|
      it "expands #{input}" do
        expect(described_class.expand_elf_dst(input, "ORIGIN", "/opt/homebrew/bin")).to eq(expected)
      end
    end

    test_each(%w[
      $ORIGINAL/../lib $ORIGIN_/../lib $ORIGIN_STORY/../lib
      ${ORIGINAL}/../lib ${ORIGIN_}/../lib ${ORIGIN_STORY}/../lib
      ${ORIGIN/../lib $ORIGIN}/../lib
    ]) do |input|
      it "passes through #{input} unchanged" do
        expect(described_class.expand_elf_dst(input, "ORIGIN", "/opt/homebrew/bin")).to eq(input)
      end
    end
  end
end
