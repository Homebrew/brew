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

  require_relative "hardware/family"
end
