# typed: strict
# frozen_string_literal: true

module ELFShim
  sig { params(offset: Integer).returns(Integer) }
  def read_uint8(offset)
    read(1, offset).unpack1("C")
  end

  sig { params(offset: Integer).returns(Integer) }
  def read_uint16(offset)
    read(2, offset).unpack1("v")
  end

  sig { returns(T::Boolean) }
  def elf?
    return @elf unless @elf.nil?

    return @elf = false if read(MAGIC_NUMBER_ASCII.size, MAGIC_NUMBER_OFFSET) != MAGIC_NUMBER_ASCII

    # Check that this ELF file is for Linux or System V.
    # OS_ABI is often set to 0 (System V), regardless of the target platform.
    @elf = [OS_ABI_LINUX, OS_ABI_SYSTEM_V].include? read_uint8(OS_ABI_OFFSET)
  end

  sig { returns(Symbol) }
  def arch
    return :dunno unless elf?

    @arch ||= case read_uint16(ARCHITECTURE_OFFSET)
    when ARCHITECTURE_I386 then :i386
    when ARCHITECTURE_X86_64 then :x86_64
    when ARCHITECTURE_POWERPC then :ppc32
    when ARCHITECTURE_POWERPC64 then :ppc64
    when ARCHITECTURE_ARM then :arm
    when ARCHITECTURE_AARCH64 then :arm64
    else :dunno
    end
  end

  sig { params(wanted_arch: Symbol).returns(T::Boolean) }
  def arch_compatible?(wanted_arch)
    return true unless elf?

    # Treat ppc64le and ppc64 the same
    wanted_arch = :ppc64 if wanted_arch == :ppc64le

    wanted_arch == arch
  end

  sig { returns(Symbol) }
  def elf_type
    return :dunno unless elf?

    @elf_type ||= case read_uint16(TYPE_OFFSET)
    when TYPE_EXECUTABLE then :executable
    when TYPE_SHARED then :dylib
    else :dunno
    end
  end

  sig { returns(T::Boolean) }
  def dylib?
    elf_type == :dylib
  end

  sig { returns(T::Boolean) }
  def binary_executable?
    elf_type == :executable
  end

  sig { returns(T::Boolean) }
  def pie?
    metadata.pie?
  end

  sig { returns(T::Boolean) }
  def dynamic_elf?
    metadata.dynamic_elf?
  end
end
