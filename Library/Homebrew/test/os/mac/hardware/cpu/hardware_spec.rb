# typed: strict
# frozen_string_literal: true

require "hardware"

RSpec.describe Hardware::CPU, :needs_macos do
  sig { params(key: String, output: String).void }
  def stub_sysctl(key, output)
    allow(described_class).to receive(:sysctl_n).with(key).and_return(output)
  end

  # `sysctl` prints `hw.cpufamily` as a signed 32-bit integer.
  sig { params(cpufamily: Integer).void }
  def stub_cpufamily(cpufamily)
    signed_cpufamily = [cpufamily].pack("L").unpack1("l")
    stub_sysctl("hw.cpufamily", "#{signed_cpufamily}\n")
  end

  describe "::arm_family" do
    test_each_hash({
      0x2c91a47e => :arm_typhoon,
      0x92fb37c8 => :arm_twister,
      0x67ceee93 => :arm_hurricane_zephyr,
      0xe81e7ef6 => :arm_monsoon_mistral,
      0x07d34b9f => :arm_vortex_tempest,
      0x462504d2 => :arm_lightning_thunder,
      0x573b5eec => :arm_firestorm_icestorm,
      0x1b588bb3 => :arm_firestorm_icestorm,
      0xda33d83d => :arm_blizzard_avalanche,
      0xfa33415e => :arm_ibiza,
      0x5f4dea93 => :arm_lobos,
      0x72015832 => :arm_palma,
      0x6f5129ac => :arm_donan,
      0x17d5b93a => :arm_brava,
      0x1d5a87e8 => :arm_hidra,
      0xf76c5b1a => :arm_sotra,
      0x6d0ccb0c => :arm_komodo,
      0x00000001 => :dunno,
    }) do |cpufamily, family|
      it "returns :#{family} when hw.cpufamily is 0x#{cpufamily.to_s(16)}" do
        stub_cpufamily(cpufamily)

        expect(described_class.arm_family).to eq(family)
      end
    end
  end

  describe "::intel_family" do
    test_each_hash({
      0x73d67300 => :core,
      0x426f69ef => :core2,
      0x78ea4fbc => :penryn,
      0x6b5a4cd2 => :nehalem,
      0x573b5eec => :westmere,
      0x5490b78c => :sandybridge,
      0x1f65e835 => :ivybridge,
      0x10b282dc => :haswell,
      0x582ed09c => :broadwell,
      0x37fc219f => :skylake,
      0x0f817246 => :kabylake,
      0x38435547 => :icelake,
      0x1cf8a03e => :cometlake,
      0x00000001 => :dunno,
    }) do |cpufamily, family|
      it "returns :#{family} when hw.cpufamily is 0x#{cpufamily.to_s(16)}" do
        stub_cpufamily(cpufamily)

        expect(described_class.intel_family).to eq(family)
      end
    end
  end

  describe "::extmodel" do
    it "returns the extended model reported by sysctl" do
      stub_sysctl("machdep.cpu.extmodel", "9\n")

      expect(described_class.extmodel).to eq(9)
    end
  end

  test_each_hash({
    aes?:                "hw.optional.aes",
    altivec?:            "hw.optional.altivec",
    avx?:                "hw.optional.avx1_0",
    avx2?:               "hw.optional.avx2_0",
    sse3?:               "hw.optional.sse3",
    ssse3?:              "hw.optional.supplementalsse3",
    sse4_2?:             "hw.optional.sse4_2",
    physical_cpu_arm64?: "hw.optional.arm64",
    virtualized?:        "kern.hv_vmm_present",
  }) do |predicate, key|
    describe "::#{predicate}" do
      it "is true when #{key} is 1" do
        stub_sysctl(key, "1\n")

        expect(described_class.public_send(predicate)).to be(true)
      end

      it "is false when #{key} is 0" do
        stub_sysctl(key, "0\n")

        expect(described_class.public_send(predicate)).to be(false)
      end

      it "is false when sysctl does not know #{key}" do
        stub_sysctl(key, "")

        expect(described_class.public_send(predicate)).to be(false)
      end
    end
  end
end
