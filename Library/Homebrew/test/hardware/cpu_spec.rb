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
      }) do |cpu, (cpuinfo, family)|
        it "returns :#{family} for #{cpu}" do
          # RSpec can't stub the private `cpuinfo` ahead of the prepended Linux
          # module, but a subclass's singleton class comes before it.
          cpu_class = Class.new(described_class)
          arm = cpuinfo.include?("CPU implementer")
          allow(cpu_class).to receive_messages(cpuinfo:, arm?: arm, intel?: !arm)

          expect(cpu_class.family).to eq(family)
        end
      end
    end
  end
end
