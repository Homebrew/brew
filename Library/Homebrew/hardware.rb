# typed: strict
# frozen_string_literal: true

require "utils/popen"

# Helper module for querying hardware information.
module Hardware
  # Helper module for querying CPU information.
  class CPU
    INTEL_32BIT_ARCHS = [:i386].freeze
    INTEL_64BIT_ARCHS = [:x86_64].freeze
    INTEL_ARCHS       = T.let((INTEL_32BIT_ARCHS + INTEL_64BIT_ARCHS).freeze, T::Array[Symbol])
    PPC_32BIT_ARCHS   = [:ppc, :ppc32, :ppc7400, :ppc7450, :ppc970].freeze
    PPC_64BIT_ARCHS   = [:ppc64, :ppc64le, :ppc970].freeze
    PPC_ARCHS         = T.let((PPC_32BIT_ARCHS + PPC_64BIT_ARCHS).freeze, T::Array[Symbol])
    ARM_64BIT_ARCHS   = [:arm64, :aarch64].freeze
    ARM_ARCHS         = ARM_64BIT_ARCHS
    ALL_ARCHS = T.let([
      *INTEL_ARCHS,
      *PPC_ARCHS,
      *ARM_ARCHS,
    ].freeze, T::Array[Symbol])

    INTEL_64BIT_OLDEST_CPU = :core2

    # Maps x86-64 `family` values to their x86-64 level and returns other
    # values unchanged.
    x86_64_levels = Hash.new { |_levels, cpu_family| cpu_family }.merge!({
      "x86_64-v1" => %w[amd_k8 amd_k8_k10_hybrid amd_k10 amd_k10_llano atom bobcat core2 merom penryn prescott
                        presler],
      "x86_64-v2" => %w[bulldozer goldmont goldmont_plus ivybridge jaguar lujiazui nehalem sandybridge silvermont
                        tremont westmere],
      "x86_64-v3" => %w[alderlake arrowlake broadwell cometlake haswell kabylake pantherlake shijidadao sierraforest
                        skylake yongfeng zen zen2 zen3],
      "x86_64-v4" => %w[cannonlake graniterapids icelake rocketlake sapphirerapids skylake_avx512
                        tigerlake zen4 zen5],
    }.flat_map { |level, cpu_families| cpu_families.product([level]) }.to_h)
    X86_64_LEVELS = T.let(x86_64_levels.freeze, T::Hash[T.nilable(String), T.nilable(String)])

    # Maps Apple silicon families to their macOS `hw.cpufamily` and Linux
    # `CPU part` IDs. Linux VMs on Apple silicon report part `0x000`.
    # When adding new families, please also update test/hardware/cpu_spec.rb.
    APPLE_SILICON_FAMILIES = T.let({
      arm_typhoon:            { cpufamily: [0x2c91a47e] },             # ARMv8.0-A (Typhoon)
      arm_twister:            { cpufamily: [0x92fb37c8] },             # ARMv8.0-A (Twister)
      arm_hurricane_zephyr:   { cpufamily: [0x67ceee93] },             # ARMv8.1-A (Hurricane, Zephyr)
      arm_monsoon_mistral:    { cpufamily: [0xe81e7ef6] },             # ARMv8.2-A (Monsoon, Mistral)
      arm_vortex_tempest:     { cpufamily: [0x07d34b9f] },             # ARMv8.3-A (Vortex, Tempest)
      arm_lightning_thunder:  { cpufamily: [0x462504d2] },             # ARMv8.4-A (Lightning, Thunder)
      arm_firestorm_icestorm: { cpufamily: [0x573b5eec, 0x1b588bb3],   # ARMv8.4-A (M1, Firestorm, Icestorm)
                                parts:     [0x022, 0x023, 0x024, 0x025, 0x028, 0x029] },
      arm_blizzard_avalanche: { cpufamily: [0xda33d83d],               # ARMv8.5-A (M2, Blizzard, Avalanche)
                                parts:     [0x032, 0x033, 0x034, 0x035, 0x038, 0x039] },
      # Linux can't tell the M3 variants apart as they share cores.
      arm_ibiza:              { cpufamily: [0xfa33415e], parts: [0x048, 0x049] }, # ARMv8.6-A (M3, Ibiza)
      arm_lobos:              { cpufamily: [0x5f4dea93] },             # ARMv8.6-A (M3 Pro, Lobos)
      arm_palma:              { cpufamily: [0x72015832] },             # ARMv8.6-A (M3 Max, Palma)
      arm_donan:              { cpufamily: [0x6f5129ac] },             # ARMv9.2-A (M4, Donan)
      arm_brava:              { cpufamily: [0x17d5b93a] },             # ARMv9.2-A (M4 Pro / M4 Max, Brava)
      arm_hidra:              { cpufamily: [0x1d5a87e8] },             # ARMv9.2-A (M5, Hidra)
      arm_sotra:              { cpufamily: [0xf76c5b1a] },             # ARMv9.2-A (M5 Pro / M5 Max, Sotra)
      arm_komodo:             { cpufamily: [0x6d0ccb0c] },             # ARMv9.2-A (M6, Komodo)
    }.freeze, T::Hash[Symbol, T::Hash[Symbol, T::Array[Integer]]])

    ROSETTA_RUNTIME_PATH = "/Library/Apple/usr/libexec/oah/libRosettaRuntime"

    @cores = T.let(nil, T.nilable(Integer))
    @bits = T.let(nil, T.nilable(Integer))

    sig { returns(T::Hash[Symbol, String]) }
    def self.optimization_flags
      @optimization_flags ||= T.let({
        dunno:              "",
        native:             arch_flag("native"),
        ivybridge:          "-march=ivybridge",
        sandybridge:        "-march=sandybridge",
        westmere:           "-march=westmere",
        nehalem:            "-march=nehalem",
        core2:              "-march=core2",
        core:               "-march=prescott",
        arm_vortex_tempest: "", # TODO: -mcpu=apple-m1 when we've patched all our GCCs to support it
        armv6:              "-march=armv6",
        armv8:              "-march=armv8-a",
        ppc64:              "-mcpu=powerpc64",
        ppc64le:            "-mcpu=powerpc64le",
      }.freeze, T.nilable(T::Hash[Symbol, String]))
    end

    sig { returns(Symbol) }
    def self.arch_32_bit
      if arm?
        :arm
      elsif intel?
        :i386
      elsif ppc32?
        :ppc32
      else
        :dunno
      end
    end

    sig { returns(Symbol) }
    def self.arch_64_bit
      if arm?
        :arm64
      elsif intel?
        :x86_64
      elsif ppc64le?
        :ppc64le
      elsif ppc64?
        :ppc64
      else
        :dunno
      end
    end

    sig { returns(Symbol) }
    def self.arch
      case bits
      when 32
        arch_32_bit
      when 64
        arch_64_bit
      else
        :dunno
      end
    end

    sig { returns(Symbol) }
    def self.type
      case RUBY_PLATFORM
      when /x86_64/, /i\d86/ then :intel
      when /arm/, /aarch64/ then :arm
      when /ppc|powerpc/ then :ppc
      else :dunno
      end
    end

    sig { returns(Symbol) }
    def self.family
      :dunno
    end

    sig { returns(Integer) }
    def self.cores
      @cores ||= begin
        cores = Utils.popen_read("getconf", "_NPROCESSORS_ONLN").chomp.to_i
        $CHILD_STATUS.success? ? cores : 1
      end
    end

    sig { returns(T.nilable(Integer)) }
    def self.bits
      @bits ||= case RUBY_PLATFORM
      when /x86_64/, /ppc64|powerpc64/, /aarch64|arm64/ then 64
      when /i\d86/, /ppc/, /arm/ then 32
      end
    end

    sig { returns(T::Boolean) }
    def self.sse4?
      RUBY_PLATFORM.to_s.include?("x86_64")
    end

    sig { returns(T::Boolean) }
    def self.is_32_bit?
      bits == 32
    end

    sig { returns(T::Boolean) }
    def self.is_64_bit?
      bits == 64
    end

    sig { returns(T::Boolean) }
    def self.intel?
      type == :intel
    end

    sig { returns(T::Boolean) }
    def self.ppc?
      type == :ppc
    end

    sig { returns(T::Boolean) }
    def self.ppc32?
      ppc? && is_32_bit?
    end

    sig { returns(T::Boolean) }
    def self.ppc64le?
      ppc? && is_64_bit? && little_endian?
    end

    sig { returns(T::Boolean) }
    def self.ppc64?
      ppc? && is_64_bit? && big_endian?
    end

    # Check whether the CPU architecture is ARM.
    #
    # @api internal
    sig { returns(T::Boolean) }
    def self.arm?
      type == :arm
    end

    # Check whether the CPU architecture is 64-bit ARM.
    sig { returns(T::Boolean) }
    def self.arm64?
      arm? && is_64_bit?
    end

    sig { returns(T::Boolean) }
    def self.little_endian?
      !big_endian?
    end

    sig { returns(T::Boolean) }
    def self.big_endian?
      [1].pack("I") == [1].pack("N")
    end

    sig { returns(T::Boolean) }
    def self.virtualized?
      false
    end

    sig { returns(T::Array[Symbol]) }
    def self.features
      []
    end

    sig { params(name: Symbol).returns(T::Boolean) }
    def self.feature?(name)
      features.include?(name)
    end

    sig { params(arch: T.any(String, Symbol)).returns(String) }
    def self.arch_flag(arch)
      return "-mcpu=#{arch}" if ppc?

      "-march=#{arch}"
    end

    sig { returns(T::Boolean) }
    def self.in_rosetta2?
      false
    end

    sig { returns(T::Boolean) }
    def self.rosetta_installed?
      false
    end
  end

  @target_cpu = T.let(nil, T.nilable(Symbol))

  sig { returns(String) }
  def self.cores_as_words
    case Hardware::CPU.cores
    when 1 then "single"
    when 2 then "dual"
    when 4 then "quad"
    when 6 then "hexa"
    when 8 then "octa"
    when 10 then "deca"
    when 12 then "dodeca"
    else
      Hardware::CPU.cores.to_s
    end
  end

  sig { params(_version: T.nilable(MacOSVersion)).returns(Symbol) }
  def self.oldest_cpu(_version = nil)
    if Hardware::CPU.intel?
      if Hardware::CPU.is_64_bit?
        Hardware::CPU::INTEL_64BIT_OLDEST_CPU
      else
        :core
      end
    elsif Hardware::CPU.arm?
      if Hardware::CPU.is_64_bit?
        :armv8
      else
        :armv6
      end
    elsif Hardware::CPU.ppc? && Hardware::CPU.is_64_bit?
      if Hardware::CPU.little_endian?
        :ppc64le
      else
        :ppc64
      end
    else
      Hardware::CPU.family
    end
  end

  # Returns a Rust flag to set the target CPU if necessary.
  # Defaults to nil.
  sig { params(arch: Symbol).returns(T.nilable(String)) }
  def self.rustflags_target_cpu(arch)
    # Rust already defaults to the oldest supported cpu for each target-triplet
    # so it's safe to ignore generic archs such as :armv6 here.
    # Rust defaults to apple-m1 since Rust 1.71 for aarch64-apple-darwin.
    @target_cpu ||= case arch
    when :core
      :prescott
    when :native, :ivybridge, :sandybridge, :westmere, :nehalem, :core2
      arch
    end
    return if @target_cpu.blank?

    "--codegen target-cpu=#{@target_cpu}"
  end

  # Returns the closest Zig target CPU for the requested brew-supported
  # architecture symbol. See `zig targets` for available CPUs.
  #
  # @see https://github.com/Homebrew/homebrew-core/issues/92282
  sig { params(arch: Symbol).returns(Symbol) }
  def self.zig_cpu(arch)
    case arch
    when :arm_vortex_tempest then :apple_m1
    when :armv6 then :arm1136j_s
    when :armv8 then :xgene1
    when :core  then :prescott
    when :dunno then :baseline
    else arch.to_s.tr("-", "_").to_sym
    end
  end
end

require "extend/os/hardware"
