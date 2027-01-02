# typed: true
# frozen_string_literal: true

require "hardware"

RSpec.describe Hardware::CPU do
  describe "::type" do
    let(:cpu_types) do
      [
        :arm,
        :intel,
        :dunno,
      ]
    end

    it "returns the current CPU's type as a symbol, or :dunno if it cannot be detected" do
      expect(cpu_types).to include(described_class.type)
    end

    it "falls back when hw.cputype cannot be detected on a Mac", :aggregate_failures, :needs_macos do
      expect(described_class).to receive(:sysctl_int).with("hw.cputype").and_return(0)

      # Unlike the previous test, we can usually assume this will never be `dunno` on a Mac.
      expect(described_class.type).not_to eq(:dunno)
    end

    context "when only the Ruby platform identifies the CPU" do
      before do
        # macOS asks sysctl first and falls back to the Ruby platform for an unknown CPU type.
        allow(described_class).to receive(:sysctl_int).with("hw.cputype").and_return(0) if OS.mac?
      end

      test_each_hash({
        "x86_64-linux"      => :intel,
        "i686-linux"        => :intel,
        "aarch64-linux"     => :arm,
        "powerpc64le-linux" => :ppc,
        "riscv64-linux"     => :dunno,
      }) do |platform, type|
        it "returns :#{type} for #{platform}" do
          stub_const("RUBY_PLATFORM", platform)

          expect(described_class.type).to eq(type)
        end
      end
    end
  end

  describe "::bits" do
    test_each_hash({
      "x86_64-linux"      => 64,
      "powerpc64le-linux" => 64,
      "arm64-darwin"      => 64,
      "i686-linux"        => 32,
      "armv7l-linux"      => 32,
      "riscv64-linux"     => nil,
    }) do |platform, bits|
      it "returns #{bits.inspect} for #{platform}" do
        stub_const("RUBY_PLATFORM", platform)
        # A subclass does not share the bits memoised for the real CPU.
        cpu = Class.new(described_class)

        expect(cpu.bits).to eq(bits)
      end
    end
  end

  describe "::arch" do
    test_each([
      [:arm, 64, :arm64],
      [:intel, 64, :x86_64],
      [:dunno, 64, :dunno],
      [:arm, 32, :arm],
      [:intel, 32, :i386],
      [:ppc, 32, :ppc32],
      [:dunno, 32, :dunno],
      [:intel, nil, :dunno],
    ]) do |type, bits, arch|
      it "returns :#{arch} for CPU type :#{type} with #{bits.inspect} bits" do
        allow(described_class).to receive_messages(type:, bits:)

        expect(described_class.arch).to eq(arch)
      end
    end

    test_each_hash({ ppc64le: false, ppc64: true }) do |arch, big_endian|
      it "returns :#{arch} for a 64-bit PowerPC CPU when big_endian? is #{big_endian}" do
        allow(described_class).to receive_messages(type: :ppc, bits: 64, big_endian?: big_endian)

        expect(described_class.arch).to eq(arch)
      end
    end
  end

  describe "::big_endian?" do
    it "matches the byte order Ruby packs native integers in" do
      expect(described_class.big_endian?).to be([1].pack("s") == [1].pack("s>"))
    end
  end

  describe "::features" do
    it "lists the CPU's features as symbols", :every_os do
      expect(described_class.features).to all(be_a(Symbol))
    end
  end

  describe "::sse4?" do
    it "reports whether the CPU supports SSE4", :every_os do
      expect(described_class.sse4?).to be(true).or be(false)
    end
  end

  describe "::virtualized?, ::in_rosetta2? and ::rosetta_installed?", :needs_linux do
    it "are only detected on macOS", :aggregate_failures do
      expect(described_class.virtualized?).to be(false)
      expect(described_class.in_rosetta2?).to be(false)
      expect(described_class.rosetta_installed?).to be(false)
    end
  end

  describe "::feature?" do
    before { allow(described_class).to receive(:features).and_return([:avx2]) }

    it "is true for a feature the CPU has" do
      expect(described_class.feature?(:avx2)).to be(true)
    end

    it "is false for a feature the CPU lacks" do
      expect(described_class.feature?(:sse4a)).to be(false)
    end
  end

  describe "::optimization_flags", :needs_linux do
    test_each_hash({
      "uses the bottle flags on ARM"   => [true, nil, "-march=armv8-a"],
      "uses `HOMEBREW_ARCH` on ARM"    => [true, "native", "-march=native"],
      "uses the native flags on Intel" => [false, nil, "-march=native"],
    }) do |description, (arm, arch, flag)|
      it description do
        ENV["HOMEBREW_ARCH"] = arch
        allow(Homebrew::EnvConfig).to receive(:odeprecated)
        allow(Hardware).to receive(:oldest_cpu).and_return(:armv8)
        cpu_class = Class.new(described_class)
        allow(cpu_class).to receive(:arm?).and_return(arm)

        expect(cpu_class.optimization_flags.fetch(:native)).to eq(flag)
      end
    end
  end

  describe "::family" do
    let(:cpu_families) do
      [
        :alderlake,
        :amd_k7,
        :amd_k8,
        :amd_k8_k10_hybrid,
        :amd_k10,
        :amd_k10_llano,
        :arm,
        :arm_blizzard_avalanche,
        :arm_brava,
        :arm_donan,
        :arm_firestorm_icestorm,
        :arm_hidra,
        :arm_hurricane_zephyr,
        :arm_ibiza,
        :arm_lightning_thunder,
        :arm_komodo,
        :arm_lobos,
        :arm_monsoon_mistral,
        :arm_palma,
        :arm_sotra,
        :arm_twister,
        :arm_typhoon,
        :arm_vortex_tempest,
        :armv7_a,
        :armv8_0_a,
        :armv8_2_a,
        :armv8_4_a,
        :armv8_6_a,
        :armv8_7_a,
        :armv9_0_a,
        :armv9_2_a,
        :armv9_3_a,
        :arrowlake,
        :atom,
        :bobcat,
        :broadwell,
        :bulldozer,
        :cannonlake,
        :cometlake,
        :core,
        :core2,
        :dothan,
        :goldmont,
        :goldmont_plus,
        :graniterapids,
        :haswell,
        :icelake,
        :ivybridge,
        :jaguar,
        :kabylake,
        :lujiazui,
        :merom,
        :nehalem,
        :pantherlake,
        :penryn,
        :ppc,
        :prescott,
        :presler,
        :rocketlake,
        :sandybridge,
        :sapphirerapids,
        :shijidadao,
        :sierraforest,
        :silvermont,
        :skylake,
        :skylake_avx512,
        :tigerlake,
        :tremont,
        :westmere,
        :yongfeng,
        :zen,
        :zen2,
        :zen3,
        :zen4,
        :zen5,
        :dunno,
      ]
    end

    it "returns the current CPU's family name as a symbol, or :dunno if it cannot be detected" do
      family = described_class.family
      expect(cpu_families.include?(family) || family.start_with?("unknown_")).to be(true)
    end

    context "when hw.cpufamily is 0x573b5eec on a Mac", :needs_macos do
      before do
        allow(described_class)
          .to receive(:sysctl_int)
          .with("hw.cpufamily")
          .and_return(0x573b5eec)
      end

      it "returns :arm_firestorm_icestorm on ARM" do
        allow(described_class).to receive_messages(arm?: true, intel?: false)

        expect(described_class.family).to eq(:arm_firestorm_icestorm)
      end

      it "returns :westmere on Intel" do
        allow(described_class).to receive_messages(arm?: false, intel?: true)

        expect(described_class.family).to eq(:westmere)
      end
    end

    context "when reading /proc/cpuinfo on Linux", :needs_linux do
      x86_families = {
        ["GenuineIntel", 0x06, 0x3a] => :ivybridge,
        ["GenuineIntel", 0x06, 0x2a] => :sandybridge,
        ["GenuineIntel", 0x06, 0x25] => :westmere,
        ["GenuineIntel", 0x06, 0x1a] => :nehalem,
        ["GenuineIntel", 0x06, 0x17] => :penryn,
        ["GenuineIntel", 0x06, 0x0f] => :merom,
        ["GenuineIntel", 0x06, 0x0d] => :dothan,
        ["GenuineIntel", 0x06, 0x1c] => :atom,
        ["GenuineIntel", 0x06, 0x5c] => :goldmont,
        ["GenuineIntel", 0x06, 0x7a] => :goldmont_plus,
        ["GenuineIntel", 0x06, 0x86] => :tremont,
        ["GenuineIntel", 0x06, 0x3c] => :haswell,
        ["GenuineIntel", 0x06, 0x3d] => :broadwell,
        ["GenuineIntel", 0x06, 0x4e] => :skylake,
        ["GenuineIntel", 0x06, 0x66] => :cannonlake,
        ["GenuineIntel", 0x06, 0x6a] => :icelake,
        ["GenuineIntel", 0x06, 0xa7] => :rocketlake,
        ["GenuineIntel", 0x06, 0x8c] => :tigerlake,
        ["GenuineIntel", 0x06, 0x97] => :alderlake,
        ["GenuineIntel", 0x06, 0xc5] => :arrowlake,
        ["GenuineIntel", 0x06, 0xcc] => :pantherlake,
        ["GenuineIntel", 0x06, 0xad] => :graniterapids,
        ["GenuineIntel", 0x06, 0xaf] => :sierraforest,
        ["GenuineIntel", 0x06, 0xcf] => :sapphirerapids,
        ["GenuineIntel", 0x0f, 0x06] => :presler,
        ["GenuineIntel", 0x0f, 0x03] => :prescott,
        ["AuthenticAMD", 0x06, 0x01] => :amd_k7,
        ["AuthenticAMD", 0x0f, 0x01] => :amd_k8,
        ["AuthenticAMD", 0x10, 0x01] => :amd_k10,
        ["AuthenticAMD", 0x11, 0x01] => :amd_k8_k10_hybrid,
        ["AuthenticAMD", 0x12, 0x01] => :amd_k10_llano,
        ["AuthenticAMD", 0x14, 0x01] => :bobcat,
        ["AuthenticAMD", 0x15, 0x01] => :bulldozer,
        ["AuthenticAMD", 0x16, 0x01] => :jaguar,
        ["HygonGenuine", 0x18, 0x00] => :zen,
        ["AuthenticAMD", 0x19, 0x01] => :zen3,
        ["AuthenticAMD", 0x19, 0x10] => :zen4,
        ["AuthenticAMD", 0x1a, 0x01] => :zen5,
        ["CentaurHauls", 0x07, 0x3b] => :lujiazui,
        ["CentaurHauls", 0x07, 0x5b] => :yongfeng,
      }.to_h do |(vendor_id, cpu_family, model), family|
        ["#{vendor_id} family #{cpu_family} model #{model}",
         ["vendor_id : #{vendor_id}\ncpu family : #{cpu_family}\nmodel : #{model}", family]]
      end

      test_each_hash({
        "Intel Cascade Lake"                     => ["vendor_id : GenuineIntel\ncpu family : 6\nmodel : 85",
                                                     :skylake_avx512],
        "Intel Bay Trail"                        => ["vendor_id : GenuineIntel\ncpu family : 6\nmodel : 55",
                                                     :silvermont],
        "AMD Naples"                             => ["vendor_id : AuthenticAMD\ncpu family : 23\nmodel : 1", :zen],
        "AMD Matisse"                            => ["vendor_id : AuthenticAMD\ncpu family : 23\nmodel : 113", :zen2],
        "Zhaoxin KX-7000"                        => ["vendor_id :   Shanghai  \ncpu family : 7\nmodel : 107",
                                                     :shijidadao],
        "Apple M3"                               => ["CPU implementer : 0x61\nCPU part : 0x049", :arm_ibiza],
        "HiSilicon Kunpeng 920"                  => ["CPU implementer : 0x48\nCPU part : 0xd01", :armv8_2_a],
        "an unknown part of a known implementer" => ["CPU implementer : 0x41\nCPU part : 0xfff", :unknown_0x41_0xfff],
        "an NVIDIA part"                         => ["CPU implementer : 0x4e\nCPU part : 0x004", :unknown_0x4e_0x4],
        "an unknown implementer"                 => ["CPU implementer : 0xff\nCPU part : 0x004", :unknown_0xff],
      }.merge(x86_families)) do |cpu, (cpuinfo, family)|
        it "returns :#{family} for #{cpu}" do
          # RSpec can't stub the private `cpuinfo` ahead of the prepended Linux
          # module, but a subclass's singleton class comes before it.
          cpu_class = Class.new(described_class)
          arm = cpuinfo.include?("CPU implementer")
          allow(cpu_class).to receive_messages(cpuinfo:, arm?: arm, intel?: !arm)

          expect(cpu_class.family).to eq(family)
        end
      end

      it "returns :dunno for a CPU that is neither ARM nor Intel" do
        cpu_class = Class.new(described_class)
        allow(cpu_class).to receive_messages(arm?: false, intel?: false)

        expect(cpu_class.family).to eq(:dunno)
      end
    end
  end

  describe "::features", :needs_linux do
    it "reads the instruction sets that the feature checks use from /proc/cpuinfo", :aggregate_failures do
      cpu_class = Class.new(described_class)
      allow(cpu_class).to receive(:cpuinfo).and_return("flags : fpu pni sse4_1 avx")

      expect(cpu_class.features).to eq([:fpu, :pni, :sse4_1, :avx])
      expect(cpu_class.sse3?).to be(true)
      expect(cpu_class.sse4?).to be(true)
      expect(cpu_class.avx?).to be(true)
      expect(cpu_class.aes?).to be(false)
    end
  end
end
