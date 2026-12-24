# typed: strict
# frozen_string_literal: true

module ELFShim
  class Metadata
    private

    # Reads the fields straight from the program headers and the dynamic section,
    # which is far faster than parsing every header with elftools. Returns nil
    # for anything unusual, such as a truncated file, to leave it to patchelf.rb.
    sig { params(file: File).returns(T.nilable(Fields)) }
    def read_directly(file)
      ident = read_bytes(file, 0, IDENT_BYTESIZE)
      return unless ident.start_with?(MAGIC_NUMBER_ASCII)
      return unless [ELFCLASS32, ELFCLASS64].include?(ident.getbyte(CLASS_OFFSET))
      return unless [ELFDATA2LSB, ELFDATA2MSB].include?(ident.getbyte(DATA_OFFSET))

      elf64 = ident.getbyte(CLASS_OFFSET) == ELFCLASS64
      # `unpack` directives for the specification's Elf_Half, Elf_Word and
      # Elf_Xword in the file's byte order. Elf_Addr and Elf_Off are a word in
      # 32-bit files and an xword in 64-bit ones.
      half, word, xword = if ident.getbyte(DATA_OFFSET) == ELFDATA2LSB
        ["v", "V", "Q<"]
      else
        ["n", "N", "Q>"]
      end
      address = elf64 ? xword : word

      # The ELF header after e_ident and each program header, field by field in
      # the specification's order. 64-bit program headers move p_flags up to keep
      # the 8-byte fields aligned.
      header_layout = {
        e_type: half, e_machine: half, e_version: word, e_entry: address, e_phoff: address, e_shoff: address,
        e_flags: word, e_ehsize: half, e_phentsize: half, e_phnum: half, e_shentsize: half, e_shnum: half,
        e_shstrndx: half
      }
      program_header_layout = if elf64
        { p_type: word, p_flags: word, p_offset: xword, p_vaddr: xword, p_paddr: xword, p_filesz: xword,
          p_memsz: xword, p_align: xword }
      else
        { p_type: word, p_offset: word, p_vaddr: word, p_paddr: word, p_filesz: word, p_memsz: word,
          p_flags: word, p_align: word }
      end
      header_bytesize = elf64 ? ELF64_HEADER_BYTESIZE : ELF32_HEADER_BYTESIZE
      program_header_bytesize = elf64 ? ELF64_PROGRAM_HEADER_BYTESIZE : ELF32_PROGRAM_HEADER_BYTESIZE

      header = read_fields(file, IDENT_BYTESIZE, header_bytesize - IDENT_BYTESIZE, header_layout)
      program_header_count = header.fetch(:e_phnum)
      # With PN_XNUM, the real count is in the first section header.
      return if program_header_count == PN_XNUM
      return if program_header_count.positive? && header.fetch(:e_phentsize) != program_header_bytesize

      program_headers = Array.new(program_header_count) do |index|
        offset = header.fetch(:e_phoff) + (index * program_header_bytesize)
        read_fields(file, offset, program_header_bytesize, program_header_layout)
      end

      # Like elftools, use the first program header of each type.
      interpreter_header = program_headers.find { |program_header| program_header.fetch(:p_type) == PT_INTERP }
      interpreter = if interpreter_header
        # Drop the last byte, which should be a NUL, as elftools does.
        read_bytes(file, interpreter_header.fetch(:p_offset), interpreter_header.fetch(:p_filesz))[0..-2]
      end
      dynamic_header = program_headers.find { |program_header| program_header.fetch(:p_type) == PT_DYNAMIC }
      if dynamic_header.nil?
        return Fields.new(dynamic_elf: false, dylib_id: nil, needed: [], interpreter:, rpath: nil, dt_flags_1: nil)
      end

      # The dynamic section's [d_tag, d_val] pairs up to DT_NULL. Like elftools,
      # use the first entry for each tag, which is the one `assoc` finds.
      entries = read_bytes(file, dynamic_header.fetch(:p_offset), dynamic_header.fetch(:p_filesz))
                .unpack("#{address}*")
                .map { |value| Integer(value) }
                .each_slice(2)
                .to_a
      return unless (null_index = entries.index { |d_tag, _| d_tag == DT_NULL })

      entries = entries.first(null_index)
      return unless (strtab = entries.assoc(DT_STRTAB)&.last)

      # Map the string table's address to a file offset as elftools does.
      strtab_header = program_headers.find do |program_header|
        p_vaddr = program_header.fetch(:p_vaddr)
        program_header.fetch(:p_type) == PT_LOAD &&
          strtab >= [p_vaddr & -program_header.fetch(:p_align), p_vaddr - program_header.fetch(:p_offset)].max &&
          strtab < p_vaddr + program_header.fetch(:p_filesz)
      end
      return if strtab_header.nil?

      strtab_offset = strtab - strtab_header.fetch(:p_vaddr) + strtab_header.fetch(:p_offset)
      soname_index = entries.assoc(DT_SONAME)&.last
      rpath_index = (entries.assoc(DT_RUNPATH) || entries.assoc(DT_RPATH))&.last
      needed_indexes = entries.filter_map { |d_tag, d_val| d_val if d_tag == DT_NEEDED }
      Fields.new(
        dynamic_elf: true,
        dylib_id:    (read_string(file, strtab_offset + soname_index) if soname_index),
        needed:      needed_indexes.map { |index| read_string(file, strtab_offset + index) },
        interpreter:,
        rpath:       (read_string(file, strtab_offset + rpath_index) if rpath_index),
        dt_flags_1:  entries.assoc(DT_FLAGS_1)&.last,
      )
    rescue EOFError
      nil
    end

    sig { params(file: File, offset: Integer, bytesize: Integer).returns(String) }
    def read_bytes(file, offset, bytesize)
      raise EOFError if offset + bytesize > file.size

      file.pread(bytesize, offset)
    end

    # Reads the integer fields `layout` names, in order, from `bytesize` bytes at
    # `offset`, where `layout` maps each field's name to its `unpack` directive.
    sig {
      params(file: File, offset: Integer, bytesize: Integer, layout: T::Hash[Symbol, String])
        .returns(T::Hash[Symbol, Integer])
    }
    def read_fields(file, offset, bytesize, layout)
      values = read_bytes(file, offset, bytesize).unpack(layout.values.join)
      layout.keys.zip(values).to_h { |name, value| [name, Integer(value)] }
    end

    sig { params(file: File, offset: Integer).returns(String) }
    def read_string(file, offset)
      raise EOFError if offset >= file.size

      file.seek(offset)
      string = file.gets("\0").to_s
      raise EOFError unless string.end_with?("\0")

      string.chop!
      # elftools returns ASCII strings as UTF-8.
      string.force_encoding(Encoding::UTF_8) if string.ascii_only?
      string
    end
  end
end
