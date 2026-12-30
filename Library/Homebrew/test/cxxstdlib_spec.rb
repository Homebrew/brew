# typed: true
# frozen_string_literal: true

require "formula"
require "cxxstdlib"

RSpec.describe CxxStdlib do
  let(:clang) { described_class.create(:libstdcxx, :clang) }
  let(:lcxx) { described_class.create(:libcxx, :clang) }

  describe "#type_string" do
    specify "formatting" do
      expect([clang.type_string, lcxx.type_string]).to eq(["libstdc++", "libc++"])
    end
  end

  describe "#inspect" do
    it "shows the compiler and the standard library" do
      expect(clang.inspect).to eq("#<CxxStdlib: clang libstdcxx>")
    end
  end
end
