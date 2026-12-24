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

    # Older bottle metadata misses paths split across movabs operands.
    prefix_patterns = MOVABS_INSTRUCTION_PREFIXES.map do |instruction_prefix|
      prefix_bytes = old_prefix.b.byteslice(0, MOVABS_OPERAND_BYTESIZE)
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

    patched_groups = T.let([], T::Array[T::Array[Pathname]])
    inode_groups.each do |group|
      file = group.fetch(0)
      # Skip text files, which do not need length-preserving replacement.
      next unless keg.binary_file?(file)

      # Skip sharballs, which appear to break if patched.
      next if Utils::Path.text_executable?(file)

      # Split binary by null characters into array and substitute new prefix for old prefix.
      Utils::Path.ensure_writable(file) do
        binary = File.binread file
        binary_strings = binary.split(/#{NULL_BYTE}/o, -1)
        match_indices = binary_strings.each_index.select do |i|
          binary_string = binary_strings.fetch(i)
          next false if binary_string.exclude?(old_prefix) || binary_string.bytesize > MAX_C_STRING_BYTESIZE

          text = String.new(binary_string, encoding: Encoding::UTF_8)
          text.valid_encoding? && text.match?(C_STRING_REGEX)
        end

        match_indices.each do |i|
          binary_strings[i] = Keg.replace_prefix_preserving_length(binary_strings.fetch(i), old_prefix, new_prefix)
        end

        # Rejoin strings by null bytes.
        patched_binary = binary_strings.join(NULL_BYTE)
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

        file.atomic_write patched_binary
        patched_groups << group
      end
    end

    # Each patch broke the file's signature, so re-sign each patched file
    # exactly once, parallelised across files.
    codesign_patched_binaries(patched_groups.map { |group| group.fetch(0) })

    patched_groups.each do |group|
      first = group.fetch(0)
      group.drop(1).each { |file| FileUtils.ln(first, file, force: true) }
    end

    patched_groups.flatten.map { |file| file.relative_path_from(path) }
  end
end
