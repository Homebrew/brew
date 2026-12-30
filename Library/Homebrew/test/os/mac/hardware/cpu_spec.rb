# typed: strict
# frozen_string_literal: true

require "hardware"

RSpec.describe Hardware::CPU, :needs_macos do
  describe "::type" do
    it "returns :intel when hw.cputype is the Intel Mach-O CPU type" do
      allow(described_class).to receive(:sysctl_n).with("hw.cputype").and_return("7\n")

      expect(described_class.type).to eq(:intel)
    end
  end

  describe "::features" do
    it "lists the CPU features reported by sysctl as lowercase symbols" do
      allow(described_class).to receive(:sysctl_n)
        .with("machdep.cpu.features", "machdep.cpu.extfeatures", "machdep.cpu.leaf7_features")
        .and_return("FPU SSE4.2\nSYSCALL XD\nAVX2\n")
      # A subclass does not share the features memoised for the real CPU.
      cpu = Class.new(described_class)

      expect(cpu.features).to eq([:fpu, :"sse4.2", :syscall, :xd, :avx2])
    end
  end

  describe "::sse4?" do
    it "is true when hw.optional.sse4_1 is 1" do
      allow(described_class).to receive(:sysctl_n).with("hw.optional.sse4_1").and_return("1\n")

      expect(described_class.sse4?).to be(true)
    end

    it "is false when sysctl does not know hw.optional.sse4_1" do
      allow(described_class).to receive(:sysctl_n).with("hw.optional.sse4_1").and_return("")

      expect(described_class.sse4?).to be(false)
    end
  end
end
