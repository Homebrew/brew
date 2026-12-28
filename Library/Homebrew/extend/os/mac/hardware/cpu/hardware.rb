# typed: strict
# frozen_string_literal: true

module Hardware
  class CPU
    sig { returns(Integer) }
    def self.extmodel
      sysctl_int("machdep.cpu.extmodel")
    end

    sig { returns(T::Boolean) }
    def self.aes?
      sysctl_bool!("hw.optional.aes")
    end

    sig { returns(T::Boolean) }
    def self.altivec?
      sysctl_bool!("hw.optional.altivec")
    end

    sig { returns(T::Boolean) }
    def self.avx?
      sysctl_bool!("hw.optional.avx1_0")
    end

    sig { returns(T::Boolean) }
    def self.avx2?
      sysctl_bool!("hw.optional.avx2_0")
    end

    sig { returns(T::Boolean) }
    def self.sse3?
      sysctl_bool!("hw.optional.sse3")
    end

    sig { returns(T::Boolean) }
    def self.ssse3?
      sysctl_bool!("hw.optional.supplementalsse3")
    end

    sig { returns(T::Boolean) }
    def self.sse4_2?
      sysctl_bool!("hw.optional.sse4_2")
    end

    # NOTE: This is more reliable than checking `uname`. `sysctl` returns
    #       the right answer even when running in Rosetta 2.
    sig { returns(T::Boolean) }
    def self.physical_cpu_arm64?
      sysctl_bool!("hw.optional.arm64")
    end

    sig { returns(T::Boolean) }
    def self.virtualized?
      sysctl_bool!("kern.hv_vmm_present")
    end

    sig { returns(Symbol) }
    def self.arm_family
      cpufamily = sysctl_int("hw.cpufamily")
      APPLE_SILICON_FAMILIES.find { |_family, ids| ids.fetch(:cpufamily).include?(cpufamily) }&.first || :dunno
    end

    sig { params(_family: T.nilable(Integer), _cpu_model: T.nilable(Integer)).returns(Symbol) }
    def self.intel_family(_family = nil, _cpu_model = nil)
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
    def self.sysctl_bool!(key)
      sysctl_int(key) == 1
    end

    sig { params(key: String).returns(Integer) }
    def self.sysctl_int(key)
      sysctl_n(key).to_i & 0xffffffff
    end

    sig { params(keys: String).returns(String) }
    def self.sysctl_n(*keys)
      (@properties ||= T.let({}, T.nilable(T::Hash[T::Array[String], String]))).fetch(keys) do
        @properties[keys] = Utils.popen_read("/usr/sbin/sysctl", "-n", args: keys)
      end
    end
  end
end
