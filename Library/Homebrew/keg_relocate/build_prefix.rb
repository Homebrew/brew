# typed: strict
# frozen_string_literal: true

class Keg
  # Serialised data such as the V8 startup snapshot in `node`'s library
  # stores strings with a length, so the bytes after a prefix there belong
  # to the next field and shifting them or NUL padding the tail corrupts
  # it. Only a chunk that could be a NUL-terminated text string is patched:
  # valid UTF-8 with no control characters other than whitespace and no
  # longer than this bound. The bound is empirical, not a language limit:
  # the longest C string found carrying a prefix, php's configure line, is
  # 3740 bytes at a 13-byte prefix and would be 6.7 KiB at a 64-byte padded
  # one, whereas `node`'s embedded `config.gypi` JSON, which is read by
  # length, exceeds 21 KiB.
  MAX_C_STRING_BYTESIZE = 16_384
  C_STRING_REGEX = /\A[\t\n\r\P{Cc}]*\z/
  private_constant :MAX_C_STRING_BYTESIZE, :C_STRING_REGEX

  AR_MAGIC = "!<arch>\n"
  # Each ar header contains a name, metadata, decimal size and trailer.
  AR_HEADER = /\G(?<name>.{16}).{32}(?<size>.{10})`\n/n
  private_constant :AR_MAGIC, :AR_HEADER

  ELF64_LITTLE_ENDIAN_MAGIC = "\x7fELF\x02\x01"
  MOVABS_REX_PREFIXES = [0x48, 0x49].freeze
  MOVABS_REGISTER_OPCODES = T.let(0xb8..0xbf, T::Range[Integer])
  movabs_instruction_prefixes = MOVABS_REX_PREFIXES.product(MOVABS_REGISTER_OPCODES.to_a).map { it.pack("C*") }
  MOVABS_INSTRUCTION_PREFIXES = T.let(movabs_instruction_prefixes.freeze, T::Array[String])
  MOVABS_INSTRUCTION_REGEX = /#{Regexp.union(MOVABS_INSTRUCTION_PREFIXES)}/n
  MOVABS_OPERAND_BYTESIZE = 8
  MOVABS_MAX_GAP_BYTESIZE = 32
  private_constant :ELF64_LITTLE_ENDIAN_MAGIC, :MOVABS_REX_PREFIXES, :MOVABS_REGISTER_OPCODES,
                   :MOVABS_INSTRUCTION_PREFIXES, :MOVABS_INSTRUCTION_REGEX,
                   :MOVABS_OPERAND_BYTESIZE, :MOVABS_MAX_GAP_BYTESIZE

  # Returns the patched files relative to the keg.
  sig {
    params(keg: Keg, old_prefix: T.any(String, Pathname), new_prefix: T.any(String, Pathname),
           files: T.nilable(T::Array[Pathname])).returns(T::Array[Pathname])
  }
  def relocate_build_prefix(keg, old_prefix, new_prefix, files: nil)
    if Sandbox.isolate_operation?
      return JSON.parse(
        Sandbox.operation("relocate_prefix", JSON.generate(path: path.to_s, keg: keg.path.to_s,
                                                           old_prefix: old_prefix.to_s, new_prefix: new_prefix.to_s,
                                                           files: files&.map(&:to_s)),
                          write_paths: [path, keg.path]),
      ).map { |file| Pathname(file) }
    end

    old_prefix = old_prefix.to_s
    new_prefix = new_prefix.to_s
    # A raw C string can only be replaced in place by an equal-or-shorter
    # string, so refuse before touching any file rather than failing midway.
    if new_prefix.bytesize > old_prefix.bytesize
      raise ArgumentError, "Cannot relocate build prefix #{old_prefix} to longer prefix #{new_prefix}"
    end

    require "macho"

    inode_groups = relocation_inode_groups(old_prefix, files)
    patched_groups = T.let([], T::Array[T::Array[Pathname]])
    files_to_sign = T.let([], T::Array[Pathname])
    inode_groups.each do |group|
      file = group.fetch(0)
      # Text files do not need length-preserving replacement and patching can break sharballs.
      next if !keg.binary_file?(file) || Utils::Path.text_executable?(file)

      binary = File.binread file
      next if signed_phar?(binary)

      patched_binary = replace_c_strings(binary, old_prefix) do |binary_string|
        relocate_c_string(binary_string, old_prefix, new_prefix, file)
      end

      Keg.replace_x86_64_prefix!(patched_binary, old_prefix, new_prefix)
      next if patched_binary == binary

      odebug "Replacing build prefix in: #{file}"
      if patched_binary.bytesize != binary.bytesize
        raise <<~EOS
          Patching failed!  Original and patched binary sizes do not match.
          Original size: #{binary.bytesize}
          Patched size: #{patched_binary.bytesize}
        EOS
      end

      Utils::Path.ensure_writable(file) { file.atomic_write patched_binary }
      patched_groups << group
      # Binary data such as terminfo entries and static archives also contain build paths.
      files_to_sign << file if MachO::Utils.magic?(binary.unpack1("N"))
    end

    # Sign each patched Mach-O file once before restoring its hardlinks.
    codesign_patched_binaries(files_to_sign)

    restore_patched_hardlinks(patched_groups)

    patched_groups.flatten.map { |file| file.relative_path_from(path) }
  end

  private

  sig { params(patched_groups: T::Array[T::Array[Pathname]]).void }
  def restore_patched_hardlinks(patched_groups)
    patched_groups.each do |group|
      first = group.fetch(0)
      group.drop(1).each { |file| FileUtils.ln(first, file, force: true) }
    end
  end

  sig { params(binary_string: String, old_prefix: String, new_prefix: String, file: Pathname).returns(String) }
  def relocate_c_string(binary_string, old_prefix, new_prefix, file)
    return binary_string if binary_string.exclude?(old_prefix)

    if binary_string.bytesize > MAX_C_STRING_BYTESIZE
      binary_string.scan(Keg.prefix_assignment_regex(old_prefix.b)) do |assignment|
        opoo <<~EOS
          Cannot relocate `#{assignment.strip}` in #{file}
          The enclosing string exceeds #{MAX_C_STRING_BYTESIZE} bytes.
        EOS
      end
      return binary_string
    end

    text = String.new(binary_string, encoding: Encoding::UTF_8)
    return binary_string if !text.valid_encoding? || !text.match?(C_STRING_REGEX)

    Keg.replace_prefix_preserving_length(binary_string, old_prefix, new_prefix)
  end

  sig {
    params(binary: String, old_prefix: String, block: T.proc.params(literal: String).returns(String)).returns(String)
  }
  def replace_c_strings(binary, old_prefix, &block)
    patched = binary.split(NULL_BYTE, -1).map!(&block).join(NULL_BYTE)
    return patched if !patched.start_with?(AR_MAGIC, ELF64_LITTLE_ENDIAN_MAGIC) || patched.exclude?(old_prefix)

    # The first literal can follow instructions or other data without a NUL.
    # Recover its boundary from the object and apply the same C string checks.
    each_object(patched) do |offset, object|
      next if object.exclude?(old_prefix)

      each_string_region(object, old_prefix) do |start, size|
        next if start + size > object.bytesize

        terminator = object.index(NULL_BYTE, start)
        next if terminator.nil? || terminator >= start + size

        literal = object[start...terminator]
        next if literal.nil?

        patched[offset + start, literal.bytesize] = yield literal
      end
    end
    patched
  end

  sig { params(object: String, old_prefix: String, block: T.proc.params(start: Integer, size: Integer).void).void }
  def each_string_region(object, old_prefix, &block)
    if object.start_with?(ELF64_LITTLE_ENDIAN_MAGIC)
      each_elf_string_region(object, old_prefix, &block)
    elsif MachO::Utils.magic64?(object.unpack1("N"))
      macho = MachO::MachOFile.new_from_bin(object)
      return unless macho.object?

      macho.segments.flat_map(&:sections).each do |section|
        yield section.offset, section.size if section.type?(:S_CSTRING_LITERALS)
      end
    end
  rescue MachO::MachOError, ELFTools::ELFError, IOError
    nil
  end

  sig { params(object: String, old_prefix: String, block: T.proc.params(start: Integer, size: Integer).void).void }
  def each_elf_string_region(object, old_prefix, &block)
    require "elftools"
    require "stringio"

    elf = ELFTools::ELFFile.new(StringIO.new(object))
    if elf.header.e_type.to_i == ELFTools::Constants::ET::ET_REL
      elf.sections_by_type(:progbits).each do |section|
        header = section.header
        next if header.sh_flags.to_i.nobits?(ELFTools::Constants::SHF::SHF_STRINGS) || header.sh_entsize.to_i != 1

        yield header.sh_offset.to_i, header.sh_size.to_i
      end
    elsif (interp = elf.segment_by_type(:interp))
      # glibc skips patchelf, so its interpreter still needs in-place relocation.
      yield interp.header.p_offset.to_i, interp.header.p_filesz.to_i
    elsif name == "glibc" && elf.section_name_table.is_a?(ELFTools::Sections::StrTabSection)
      # On x86-64 the loader's --list-diagnostics copy follows a CPU table
      # without a NUL. Recover only the exact keg library directory.
      rodata = elf.section_by_name(".rodata")
      return unless rodata

      system_dir = "#{old_prefix}/Cellar/#{name}/#{path.basename}/lib/\0".b
      offset = rodata.data&.index(system_dir)
      yield rodata.header.sh_offset.to_i + offset, system_dir.bytesize if offset
    end
  end

  sig { params(binary: String, block: T.proc.params(offset: Integer, object: String).void).void }
  def each_object(binary, &block)
    return yield 0, binary unless binary.start_with?(AR_MAGIC)

    offset = AR_MAGIC.bytesize
    while (header = AR_HEADER.match(binary, offset))
      length = header[:size].to_s.strip
      return unless length.match?(/\A\d+\z/)

      size = length.to_i
      start = header.end(0)
      return if start + size > binary.bytesize

      # ar aligns members to even offsets. BSD extended names occupy the
      # first bytes of the member and count towards its recorded size.
      offset = start + size + (size % 2)
      name_size = header[:name].to_s[%r{\A#1/(\d+) *\z}, 1].to_i
      next if name_size > size

      object = binary.byteslice(start + name_size, size - name_size)
      yield start + name_size, object if object
    end
  end

  sig { params(old_prefix: String, files: T.nilable(T::Array[Pathname])).returns(T::Array[T::Array[Pathname]]) }
  def relocation_inode_groups(old_prefix, files)
    # Older bottle metadata misses paths split across movabs operands.
    prefix_bytes = old_prefix.b.byteslice(0, MOVABS_OPERAND_BYTESIZE)
    prefix_patterns = MOVABS_INSTRUCTION_PREFIXES.map do |instruction_prefix|
      "#{instruction_prefix}#{prefix_bytes}"
    end
    prefix_patterns << old_prefix.b if files.nil?

    # Hardlinked names share one inode: patch it once through the first name
    # and re-link the rest afterwards, as the patched file gets a new inode.
    inode_groups = files_matching_by_inode(prefix_patterns.join("\n"))
    if files
      candidates = keg_files(files) | inode_groups.flatten
      # Bottle metadata records one name per inode, so the other names of a
      # hardlinked file are only found by a walk; do that only when needed.
      hardlinked_inodes = candidates.select { |file| file.stat.nlink > 1 }.to_set { |file| file.stat.ino }
      unless hardlinked_inodes.empty?
        path.find do |file|
          next if file.symlink? || !file.file?

          candidates << file if hardlinked_inodes.include?(file.stat.ino)
        end
      end
      inode_groups = candidates.uniq.group_by { |file| file.stat.ino }.values
    end
    inode_groups
  end
end
