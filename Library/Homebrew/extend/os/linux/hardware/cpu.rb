# typed: strict
# frozen_string_literal: true

module OS
  module Linux
    module Hardware
      module CPU
        module ClassMethods
          extend T::Helpers

          requires_ancestor { T.class_of(::Hardware::CPU) }

          HEX_BASE = 16

          # Maps `CPU implementer` and `CPU part` IDs to families.
          # See https://en.wikipedia.org/wiki/ARM_architecture_family#Cores
          # and https://github.com/llvm/llvm-project/blob/main/llvm/lib/TargetParser/Host.cpp
          arm_families = {
            0x41 => { # Arm
              armv7_a:   [0xc05, 0xc07, 0xc08, 0xc09, 0xc0f, 0xc0e],
              armv8_0_a: [0xd04, 0xd03, 0xd07, 0xd08, 0xd09, 0xd02],
              armv8_2_a: [0xd05, 0xd0a, 0xd0b, 0xd0d, 0xd0e, 0xd41, 0xd42, 0xd44, 0xd0c, 0xd06, 0xd4a, 0xd43,
                          0xd4b, 0xd4c],
              armv8_4_a: [0xd40],
              armv9_0_a: [0xd46, 0xd47, 0xd4d, 0xd48, 0xd4e, 0xd49, 0xd4f],
              armv9_2_a: [0xd80, 0xd81, 0xd82, 0xd83, 0xd84, 0xd85, 0xd88, 0xd89, 0xd8e, 0xd8f, 0xd87],
              armv9_3_a: [0xd8a, 0xd90, 0xd8b, 0xd8c],
            },
            0x48 => { # HiSilicon
              armv8_2_a: [0xd01],
            },
            0x4e => {}, # NVIDIA
            0x51 => { # Qualcomm
              armv8_0_a: [0x800, 0x801, 0xc00],
              armv8_2_a: [0x802, 0x803, 0x804, 0x805],
              armv8_6_a: [0x001],
            },
            0x61 => ::Hardware::CPU::APPLE_SILICON_FAMILIES.transform_values { |ids| ids.fetch(:parts, []) },
            0xc0 => { # Ampere
              armv8_6_a: [0xac3, 0xac4],
              armv8_7_a: [0xac5],
            },
          }.transform_values { |families| families.flat_map { |family, parts| parts.product([family]) }.to_h }
          ARM_FAMILIES = T.let(arm_families.freeze, T::Hash[Integer, T::Hash[Integer, Symbol]])

          sig { returns(T::Hash[Symbol, String]) }
          def optimization_flags
            return @optimization_flags if @optimization_flags

            flags = super.dup
            # Some GCC versions fail or build programs that crash with `-march=native`
            # on ARM CPUs, so use the same flags as bottles by default.
            flags[:native] = if arm? && ENV["HOMEBREW_ARCH"].blank?
              flags.fetch(::Hardware.oldest_cpu)
            else
              arch_flag(Homebrew::EnvConfig.arch)
            end
            @optimization_flags = T.let(flags, T.nilable(T::Hash[Symbol, String]))
            flags
          end

          sig { returns(Symbol) }
          def family
            if arm?
              implementer = cpuinfo[/^CPU implementer\s*: (0x\h+)$/i, 1].to_s.hex
              cpu_model = cpuinfo[/^CPU part\s*: (0x\h+)$/i, 1].to_s.hex

              arm_family(implementer, cpu_model)
            elsif intel?
              # See https://software.intel.com/en-us/articles/intel-architecture-and-processor-identification-with-cpuid-model-and-family-numbers
              # and https://github.com/llvm/llvm-project/blob/main/llvm/lib/TargetParser/Host.cpp
              # and https://en.wikipedia.org/wiki/List_of_Intel_CPU_microarchitectures#Roadmap
              vendor_id = cpuinfo[/^vendor_id\s*: (.*)/, 1]&.strip
              cpu_family = cpuinfo[/^cpu family\s*: ([0-9]+)/, 1].to_i
              cpu_model = cpuinfo[/^model\s*: ([0-9]+)/, 1].to_i
              unknown = :"unknown_0x#{cpu_family.to_s(HEX_BASE)}_0x#{cpu_model.to_s(HEX_BASE)}"
              case vendor_id
              # Typo by Intel: https://en.wikipedia.org/wiki/CPUID#:~:text=%22GenuineIotel
              when "GenuineIntel", "GenuineIotel"
                intel_family(cpu_family, cpu_model)
              # Hygon are rebranded AMD chips: https://en.wikipedia.org/wiki/Hygon_Information_Technology
              when "AuthenticAMD", "HygonGenuine"
                amd_family(cpu_family, cpu_model)
              # Zhaoxin report `  Shanghai  ` or, like VIA, `CentaurHauls`.
              when "Shanghai", "CentaurHauls"
                zhaoxin_family(cpu_family, cpu_model)
              end || unknown
            else
              :dunno
            end
          end

          sig { params(implementer: Integer, cpu_model: Integer).returns(Symbol) }
          def arm_family(implementer, cpu_model)
            unknown = "unknown_0x#{implementer.to_s(HEX_BASE)}"
            parts = ARM_FAMILIES[implementer]
            return unknown.to_sym unless parts

            parts[cpu_model] || :"#{unknown}_0x#{cpu_model.to_s(HEX_BASE)}"
          end

          # Supported CPU instructions
          sig { returns(T::Array[String]) }
          def flags
            return @flags if @flags

            flags = cpuinfo[/^(?:flags|Features)\s*: (.*)/, 1]&.split || []
            @flags = T.let(flags, T.nilable(T::Array[String]))
            flags
          end

          # Compatibility with Mac method, which returns lowercase symbols
          # instead of strings.
          sig { returns(T::Array[Symbol]) }
          def features
            @features ||= T.let(flags.map(&:intern), T.nilable(T::Array[Symbol]))
          end

          %w[aes altivec avx avx2 lm ssse3 sse4_2].each do |flag|
            define_method(:"#{flag}?") do
              T.bind(self, OS::Linux::Hardware::CPU::ClassMethods)
              flags.include? flag
            end
          end

          sig { returns(T::Boolean) }
          def sse3?
            flags.include?("pni") || flags.include?("sse3")
          end

          sig { returns(T::Boolean) }
          def sse4?
            flags.include? "sse4_1"
          end

          INTEL_FAMILY_6 = T.let({
            ivybridge:      [0x3a, 0x3e],
            sandybridge:    [0x2a, 0x2d],
            westmere:       [0x25, 0x2c, 0x2f],
            nehalem:        [0x1a, 0x1e, 0x1f, 0x2e],
            penryn:         [0x17, 0x1d],
            merom:          [0x0f, 0x16],
            dothan:         [0x0d],
            atom:           [0x1c, 0x26, 0x27, 0x35, 0x36],
            silvermont:     [0x37, 0x4a, 0x4c, 0x4d, 0x5a, 0x5d],
            goldmont:       [0x5c, 0x5f],
            goldmont_plus:  [0x7a],
            tremont:        [0x86, 0x8a, 0x96, 0x9c],
            haswell:        [0x3c, 0x3f, 0x45, 0x46],
            broadwell:      [0x3d, 0x47, 0x4f, 0x56],
            skylake:        [0x4e, 0x5e, 0x8e, 0x9e, 0xa5, 0xa6],
            skylake_avx512: [0x55],
            cannonlake:     [0x66],
            icelake:        [0x6a, 0x6c, 0x7d, 0x7e],
            rocketlake:     [0xa7],
            tigerlake:      [0x8c, 0x8d],
            alderlake:      [0x97, 0x9a, 0xbe, 0xb7, 0xba, 0xbf, 0xaa, 0xac],
            arrowlake:      [0xc5, 0xb5, 0xc6, 0xbd],
            pantherlake:    [0xcc, 0xd5],
            graniterapids:  [0xad, 0xae],
            sierraforest:   [0xaf],
            sapphirerapids: [0xcf, 0x8f],
          }.freeze, T::Hash[Symbol, T::Array[Integer]])
          private_constant :INTEL_FAMILY_6

          sig { params(family: Integer, cpu_model: Integer).returns(T.nilable(Symbol)) }
          def intel_family(family, cpu_model)
            case family
            when 0x06
              INTEL_FAMILY_6.find { |_, models| models.include?(cpu_model) }&.first
            when 0x0f
              { 0x06 => :presler, 0x03 => :prescott, 0x04 => :prescott }[cpu_model]
            end
          end

          sig { params(family: Integer, cpu_model: Integer).returns(T.nilable(Symbol)) }
          def amd_family(family, cpu_model)
            case family
            when 0x06 then :amd_k7
            when 0x0f then :amd_k8
            when 0x10 then :amd_k10
            when 0x11 then :amd_k8_k10_hybrid
            when 0x12 then :amd_k10_llano
            when 0x14 then :bobcat
            when 0x15 then :bulldozer
            when 0x16 then :jaguar
            when 0x17
              case cpu_model
              when 0x30..0x3f, 0x47, 0x60..0x7f, 0x84..0x87, 0x90..0xaf then :zen2
              else :zen
              end
            when 0x18 then :zen
            when 0x19
              case cpu_model
              when ..0x0f, 0x20..0x5f then :zen3
              when 0x10..0x1f, 0x60..0x7f, 0xa0..0xaf then :zen4
              end
            when 0x1a then :zen5
            end
          end

          # See https://github.com/gcc-mirror/gcc/blob/master/gcc/common/config/i386/cpuinfo.h
          sig { params(family: Integer, cpu_model: Integer).returns(T.nilable(Symbol)) }
          def zhaoxin_family(family, cpu_model)
            return if family != 0x07

            case cpu_model
            when 0x3b then :lujiazui
            when 0x5b then :yongfeng
            when 0x6b then :shijidadao
            end
          end

          private

          sig { returns(String) }
          def cpuinfo
            @cpuinfo ||= T.let(File.read("/proc/cpuinfo"), T.nilable(String))
          end
        end
      end
    end
  end
end

Hardware::CPU.singleton_class.prepend(OS::Linux::Hardware::CPU::ClassMethods)
