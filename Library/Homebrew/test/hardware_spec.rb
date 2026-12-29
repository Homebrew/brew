# typed: strict
# frozen_string_literal: true

require "hardware"

RSpec.describe Hardware do
  describe ".rustflags_target_cpu" do
    it "returns the flag for the given arch after a call for another arch" do
      described_class.rustflags_target_cpu(:core2)

      expect(described_class.rustflags_target_cpu(:nehalem)).to eq("--codegen target-cpu=nehalem")
    end

    it "uses Rust's name for the oldest Intel CPU family" do
      expect(described_class.rustflags_target_cpu(:core)).to eq("--codegen target-cpu=prescott")
    end
  end

  describe ".cores_as_words" do
    test_each_hash({
      1  => "single",
      2  => "dual",
      4  => "quad",
      6  => "hexa",
      8  => "octa",
      10 => "deca",
      12 => "dodeca",
      16 => "16",
    }) do |cores, words|
      it "describes #{cores} CPU cores as #{words}" do
        allow(Hardware::CPU).to receive(:cores).and_return(cores)

        expect(described_class.cores_as_words).to eq(words)
      end
    end
  end

  describe ".oldest_cpu", :needs_linux do
    powerpc64 = { intel?: false, arm?: false, ppc?: true, is_64_bit?: true }
    test_each_hash({
      "a 64-bit Intel CPU"                 => [{ intel?: true, is_64_bit?: true }, Hardware::CPU::INTEL_64BIT_OLDEST_CPU],
      "a 32-bit Intel CPU"                 => [{ intel?: true, is_64_bit?: false }, :core],
      "a 64-bit ARM CPU"                   => [{ intel?: false, arm?: true, is_64_bit?: true }, :armv8],
      "a 32-bit ARM CPU"                   => [{ intel?: false, arm?: true, is_64_bit?: false }, :armv6],
      "a little-endian 64-bit PowerPC CPU" => [powerpc64.merge(little_endian?: true), :ppc64le],
      "a big-endian 64-bit PowerPC CPU"    => [powerpc64.merge(little_endian?: false), :ppc64],
      "any other CPU"                      => [{ intel?: false, arm?: false, ppc?: false, family: :dunno }, :dunno],
    }) do |cpu, (cpu_traits, oldest_cpu)|
      it "is :#{oldest_cpu} for #{cpu}" do
        allow(Hardware::CPU).to receive_messages(cpu_traits)

        expect(described_class.oldest_cpu).to eq(oldest_cpu)
      end
    end
  end

  describe ".zig_cpu" do
    it "returns a specific Zig target CPU for known archs" do
      Hardware::CPU.optimization_flags.each_key do |arch|
        next if arch == :dunno

        expect(described_class.zig_cpu(arch)).not_to be :baseline
      end
    end

    it "returns baseline Zig target CPU for unknown arch" do
      expect(described_class.zig_cpu(:dunno)).to be :baseline
    end

    it "converts GCC -march with dashes to Zig-equivalent target CPU" do
      expect(described_class.zig_cpu(:"x86-64-v4")).to be :x86_64_v4
    end
  end
end
