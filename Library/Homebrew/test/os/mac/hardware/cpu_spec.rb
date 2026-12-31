# typed: strict
# frozen_string_literal: true

require "hardware"

RSpec.describe Hardware::CPU, :needs_macos do
  describe "::type" do
    test_each_hash({ "7" => :intel, "16777228" => :arm }) do |cpu_type, type|
      it "returns :#{type} when hw.cputype is the Mach-O CPU type #{cpu_type}" do
        allow(described_class).to receive(:sysctl_n).with("hw.cputype").and_return("#{cpu_type}\n")

        expect(described_class.type).to eq(type)
      end
    end
  end

  describe "::family" do
    it "is unknown for a CPU that is neither ARM nor Intel" do
      allow(described_class).to receive(:type).and_return(:dunno)

      expect(described_class.family).to eq(:dunno)
    end
  end

  describe "::in_rosetta2?" do
    it "is true when macOS translates the process" do
      allow(described_class).to receive(:sysctl_n).with("sysctl.proc_translated").and_return("1\n")

      expect(described_class.in_rosetta2?).to be(true)
    end
  end

  describe "::rosetta_installed?" do
    it "is true when the Rosetta 2 runtime exists" do
      stub_const("Hardware::CPU::ROSETTA_RUNTIME_PATH", mktmpdir.to_s)

      expect(described_class.rosetta_installed?).to be(true)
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
