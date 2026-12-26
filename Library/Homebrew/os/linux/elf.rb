# typed: strict
# frozen_string_literal: true

require "os/linux/ld"
require "os/linux/elf/header"

# {Pathname} extension for dealing with ELF files.
# @see https://en.wikipedia.org/wiki/Executable_and_Linkable_Format#File_header
module ELFShim
  extend T::Helpers

  MAGIC_NUMBER_OFFSET = 0
  private_constant :MAGIC_NUMBER_OFFSET
  MAGIC_NUMBER_ASCII = "\x7fELF"
  private_constant :MAGIC_NUMBER_ASCII

  OS_ABI_OFFSET = 0x07
  private_constant :OS_ABI_OFFSET
  OS_ABI_SYSTEM_V = 0
  private_constant :OS_ABI_SYSTEM_V
  OS_ABI_LINUX = 3
  private_constant :OS_ABI_LINUX

  TYPE_OFFSET = 0x10
  private_constant :TYPE_OFFSET
  TYPE_EXECUTABLE = 2
  private_constant :TYPE_EXECUTABLE
  TYPE_SHARED = 3
  private_constant :TYPE_SHARED

  ARCHITECTURE_OFFSET = 0x12
  private_constant :ARCHITECTURE_OFFSET
  ARCHITECTURE_I386 = 0x3
  private_constant :ARCHITECTURE_I386
  ARCHITECTURE_POWERPC = 0x14
  private_constant :ARCHITECTURE_POWERPC
  ARCHITECTURE_POWERPC64 = 0x15
  private_constant :ARCHITECTURE_POWERPC64
  ARCHITECTURE_ARM = 0x28
  private_constant :ARCHITECTURE_ARM
  ARCHITECTURE_X86_64 = 0x3E
  private_constant :ARCHITECTURE_X86_64
  ARCHITECTURE_AARCH64 = 0xB7
  private_constant :ARCHITECTURE_AARCH64

  requires_ancestor { Pathname }

  sig { params(path: T.anything).void }
  def initialize(path)
    @elf = T.let(nil, T.nilable(T::Boolean))
    @arch = T.let(nil, T.nilable(Symbol))
    @elf_type = T.let(nil, T.nilable(Symbol))
    @rpath = T.let(nil, T.nilable(String))
    @interpreter = T.let(nil, T.nilable(String))
    @dynamic_elf = T.let(nil, T.nilable(T::Boolean))
    @metadata = T.let(nil, T.nilable(Metadata))
    @section_names = T.let(nil, T.nilable(T::Array[String]))

    super
  end

  # The runtime search path, such as:
  # "/lib:/usr/lib:/usr/local/lib"
  sig { returns(T.nilable(String)) }
  def rpath
    metadata.rpath
  end

  # An array of runtime search path entries, such as:
  # ["/lib", "/usr/lib", "/usr/local/lib"]
  sig { returns(T::Array[String]) }
  def rpaths
    Array(rpath&.split(":"))
  end

  sig { returns(T.nilable(String)) }
  def interpreter
    metadata.interpreter
  end

  sig { params(interpreter: T.nilable(String), rpath: T.nilable(String)).void }
  def patch!(interpreter: nil, rpath: nil)
    return if interpreter.blank? && rpath.blank?

    save_using_patchelf_rb interpreter, rpath
  end

  # Only bottling needs these and reading every section header costs far more
  # than the rest of {Metadata}, so read them separately on demand.
  sig { returns(T::Array[String]) }
  def section_names
    @section_names ||= begin
      require "elftools"
      open("rb") { |file| ELFTools::ELFFile.new(file).sections.map(&:name).compact_blank }
    end
  end

  # Helper class for reading metadata from an ELF file.
  class Metadata
    # Values from the ELF specification for the fields {#read_directly} reads.
    # @see https://refspecs.linuxfoundation.org/elf/gabi4+/contents.html
    IDENT_BYTESIZE = 16
    CLASS_OFFSET = 4
    DATA_OFFSET = 5
    ELFCLASS32 = 1
    ELFCLASS64 = 2
    ELFDATA2LSB = 1
    ELFDATA2MSB = 2
    ELF32_HEADER_BYTESIZE = 52
    ELF64_HEADER_BYTESIZE = 64
    ELF32_PROGRAM_HEADER_BYTESIZE = 32
    ELF64_PROGRAM_HEADER_BYTESIZE = 56
    PN_XNUM = 0xffff
    PT_LOAD = 1
    PT_DYNAMIC = 2
    PT_INTERP = 3
    DT_NULL = 0
    DT_NEEDED = 1
    DT_STRTAB = 5
    DT_SONAME = 14
    DT_RPATH = 15
    DT_RUNPATH = 29
    DT_FLAGS_1 = 0x6ffffffb
    DF_1_NODEFLIB = 0x800
    DF_1_PIE = 0x08000000
    private_constant :IDENT_BYTESIZE, :CLASS_OFFSET, :DATA_OFFSET, :ELFCLASS32, :ELFCLASS64, :ELFDATA2LSB,
                     :ELFDATA2MSB, :ELF32_HEADER_BYTESIZE, :ELF64_HEADER_BYTESIZE, :ELF32_PROGRAM_HEADER_BYTESIZE,
                     :ELF64_PROGRAM_HEADER_BYTESIZE, :PN_XNUM, :PT_LOAD, :PT_DYNAMIC, :PT_INTERP, :DT_NULL,
                     :DT_NEEDED, :DT_STRTAB, :DT_SONAME, :DT_RPATH, :DT_RUNPATH, :DT_FLAGS_1, :DF_1_NODEFLIB,
                     :DF_1_PIE

    # Everything {Metadata} reads from a file. {#read_directly} and the
    # `patchelf.rb` fallback each return all of it or nothing, so when the
    # first gives up part of the way through, nothing it read is kept.
    class Fields < T::Struct
      const :dynamic_elf, T::Boolean
      const :dylib_id, T.nilable(String)
      const :needed, T::Array[String]
      const :interpreter, T.nilable(String)
      const :rpath, T.nilable(String)
      const :dt_flags_1, T.nilable(Integer)
    end
    private_constant :Fields

    sig { returns(ELFShim) }
    attr_reader :path

    sig { returns(T.nilable(String)) }
    attr_reader :dylib_id

    sig { returns(T::Boolean) }
    def dynamic_elf?
      @dynamic_elf
    end

    sig { returns(T.nilable(String)) }
    attr_reader :interpreter

    sig { returns(T.nilable(String)) }
    attr_reader :rpath

    sig { params(path: ELFShim).void }
    def initialize(path)
      @path = path
      @dylibs = T.let(nil, T.nilable(T::Array[String]))

      fields = path.open("rb") { |file| read_directly(file) }
      if fields.nil?
        patcher = path.patchelf_patcher
        dynamic_segment = patcher.elf.segment_by_type(:dynamic)
        dynamic_elf = dynamic_segment.present?
        dylib_id, needed = if dynamic_elf
          [patcher.soname, patcher.needed]
        else
          [nil, []]
        end
        fields = Fields.new(dynamic_elf:, dylib_id:, needed:, interpreter: patcher.interpreter,
                            rpath: patcher.runpath || patcher.rpath,
                            dt_flags_1: dynamic_segment&.tag_by_type(:flags_1)&.value)
      end
      @dynamic_elf = T.let(fields.dynamic_elf, T::Boolean)
      @dylib_id = T.let(fields.dylib_id, T.nilable(String))
      @needed = T.let(fields.needed, T::Array[String])
      @interpreter = T.let(fields.interpreter, T.nilable(String))
      @rpath = T.let(fields.rpath, T.nilable(String))
      @dt_flags_1 = T.let(fields.dt_flags_1, T.nilable(Integer))
    end
  end

  require_relative "elf/reader"
  require_relative "elf/libraries"
  private_constant :Metadata

  sig { params(new_interpreter: T.nilable(String), new_rpath: T.nilable(String)).void }
  def save_using_patchelf_rb(new_interpreter, new_rpath)
    patcher = patchelf_patcher
    patcher.interpreter = new_interpreter if new_interpreter.present?
    patcher.rpath = new_rpath if new_rpath.present?
    patcher.save(patchelf_compatible: true)
  end

  # Don't cache the patcher; it keeps the ELF file open so long as it is alive.
  # Instead, for read-only access to the ELF file's metadata, fetch it and cache
  # it with {Metadata}.
  # PatchELF is loaded lazily inside this method, so avoid evaluating its return
  # type at runtime before the constant is defined.
  T::Sig::WithoutRuntime.sig { returns(::PatchELF::Patcher) }
  def patchelf_patcher
    require "patchelf"
    ::PatchELF::Patcher.new to_s, on_error: :silent
  end

  sig { returns(Metadata) }
  def metadata
    @metadata ||= Metadata.new(self)
  end
  private :metadata

  sig { returns(T.nilable(String)) }
  def dylib_id
    metadata.dylib_id
  end

  sig { params(except: Symbol, resolve_variable_references: T::Boolean).returns(T::Array[String]) }
  def dynamically_linked_libraries(except: :none, resolve_variable_references: true)
    metadata.dylibs
  end
end
require "os/linux/elf/os"
