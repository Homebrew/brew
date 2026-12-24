# typed: strict
# frozen_string_literal: true

module Hardware
  class CPU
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
  end
end
