# typed: strict
# frozen_string_literal: true

module Hardware
  class CPU
    class << self
      sig { returns(Integer) }
      def extmodel
        sysctl_int("machdep.cpu.extmodel")
      end

      sig { returns(T::Boolean) }
      def aes?
        sysctl_bool!("hw.optional.aes")
      end

      sig { returns(T::Boolean) }
      def altivec?
        sysctl_bool!("hw.optional.altivec")
      end

      sig { returns(T::Boolean) }
      def avx?
        sysctl_bool!("hw.optional.avx1_0")
      end

      sig { returns(T::Boolean) }
      def avx2?
        sysctl_bool!("hw.optional.avx2_0")
      end

      sig { returns(T::Boolean) }
      def sse3?
        sysctl_bool!("hw.optional.sse3")
      end

      sig { returns(T::Boolean) }
      def ssse3?
        sysctl_bool!("hw.optional.supplementalsse3")
      end

      sig { returns(T::Boolean) }
      def sse4_2?
        sysctl_bool!("hw.optional.sse4_2")
      end

      # NOTE: This is more reliable than checking `uname`. `sysctl` returns
      #       the right answer even when running in Rosetta 2.
      sig { returns(T::Boolean) }
      def physical_cpu_arm64?
        sysctl_bool!("hw.optional.arm64")
      end

      sig { returns(T::Boolean) }
      def virtualized?
        sysctl_bool!("kern.hv_vmm_present")
      end

      sig { returns(Symbol) }
      def arm_family
        case sysctl_int("hw.cpufamily")
        when 0x2c91a47e             # ARMv8.0-A (Typhoon)
          :arm_typhoon
        when 0x92fb37c8             # ARMv8.0-A (Twister)
          :arm_twister
        when 0x67ceee93             # ARMv8.1-A (Hurricane, Zephyr)
          :arm_hurricane_zephyr
        when 0xe81e7ef6             # ARMv8.2-A (Monsoon, Mistral)
          :arm_monsoon_mistral
        when 0x07d34b9f             # ARMv8.3-A (Vortex, Tempest)
          :arm_vortex_tempest
        when 0x462504d2             # ARMv8.4-A (Lightning, Thunder)
          :arm_lightning_thunder
        when 0x573b5eec, 0x1b588bb3 # ARMv8.4-A (Firestorm, Icestorm)
          :arm_firestorm_icestorm
        when 0xda33d83d             # ARMv8.5-A (Blizzard, Avalanche)
          :arm_blizzard_avalanche
        when 0xfa33415e             # ARMv8.6-A (M3, Ibiza)
          :arm_ibiza
        when 0x5f4dea93             # ARMv8.6-A (M3 Pro, Lobos)
          :arm_lobos
        when 0x72015832             # ARMv8.6-A (M3 Max, Palma)
          :arm_palma
        when 0x6f5129ac             # ARMv9.2-A (M4, Donan)
          :arm_donan
        when 0x17d5b93a             # ARMv9.2-A (M4 Pro / M4 Max, Brava)
          :arm_brava
        when 0x1d5a87e8             # ARMv9.2-A (M5, Hidra)
          :arm_hidra
        when 0xf76c5b1a             # ARMv9.2-A (M5 Pro / M5 Max, Sotra)
          :arm_sotra
        when 0x6d0ccb0c             # ARMv9.2-A (M6, Komodo)
          :arm_komodo
        else
          # When adding new ARM CPU families, please also update
          # test/hardware/cpu_spec.rb to include the new families.
          :dunno
        end
      end

      sig { params(_family: T.nilable(Integer), _cpu_model: T.nilable(Integer)).returns(Symbol) }
      def intel_family(_family = nil, _cpu_model = nil)
        case sysctl_int("hw.cpufamily")
        when 0x73d67300 # Yonah: Core Solo/Duo
          :core
        when 0x426f69ef # Merom: Core 2 Duo
          :core2
        when 0x78ea4fbc # Penryn
          :penryn
        when 0x6b5a4cd2 # Nehalem
          :nehalem
        when 0x573b5eec # Westmere
          :westmere
        when 0x5490b78c # Sandy Bridge
          :sandybridge
        when 0x1f65e835 # Ivy Bridge
          :ivybridge
        when 0x10b282dc # Haswell
          :haswell
        when 0x582ed09c # Broadwell
          :broadwell
        when 0x37fc219f # Skylake
          :skylake
        when 0x0f817246 # Kaby Lake
          :kabylake
        when 0x38435547 # Ice Lake
          :icelake
        when 0x1cf8a03e # Comet Lake
          :cometlake
        else
          :dunno
        end
      end

      sig { params(key: String).returns(T::Boolean) }
      def sysctl_bool!(key)
        sysctl_int(key) == 1
      end

      sig { params(key: String).returns(Integer) }
      def sysctl_int(key)
        (@integer_properties ||= T.let({}, T.nilable(T::Hash[String, Integer]))).fetch(key) do
          require "os/mac/ffi/sysctl"
          @integer_properties[key] = OS::Mac::FFI::Sysctl.integer(key) & 0xffffffff
        end
      end

      sig { params(keys: String).returns(String) }
      def sysctl_n(*keys)
        (@properties ||= T.let({}, T.nilable(T::Hash[T::Array[String], String]))).fetch(keys) do
          @properties[keys] = Utils.popen_read("/usr/sbin/sysctl", "-n", args: keys)
        end
      end
    end
  end
end
