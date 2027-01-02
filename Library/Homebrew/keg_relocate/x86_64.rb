# typed: strict
# frozen_string_literal: true

class Keg
  sig { params(old_prefix: String).returns(Regexp) }
  def self.movabs_prefix_pattern(old_prefix)
    # Allow intervening stores and loads, but never skip another movabs.
    pattern = "#{old_prefix}/".b.bytes.each_slice(MOVABS_OPERAND_BYTESIZE).map do |bytes|
      chunk = bytes.pack("C*")
      remaining_bytes = MOVABS_OPERAND_BYTESIZE - chunk.bytesize
      "#{MOVABS_INSTRUCTION_REGEX}(#{Regexp.escape(chunk)}).{#{remaining_bytes}}"
    end
    Regexp.new(pattern.join("(?:(?!#{MOVABS_INSTRUCTION_REGEX}).){0,#{MOVABS_MAX_GAP_BYTESIZE}}?"),
               Regexp::MULTILINE | Regexp::NOENCODING)
  end
  private_class_method :movabs_prefix_pattern

  # Compilers can copy a path using successive movabs operands. Only replace
  # complete prefixes in executable x86-64 ELF sections, keeping operand sizes.
  sig { params(binary: String, old_prefix: String, new_prefix: String).void }
  def self.replace_x86_64_prefix!(binary, old_prefix, new_prefix)
    return unless binary.start_with?(ELF64_LITTLE_ENDIAN_MAGIC)

    require "elftools"
    require "stringio"

    elf = ELFTools::ELFFile.new(StringIO.new(binary))
    return if elf.header.e_machine.to_i != ELFTools::Constants::EM::EM_X86_64

    pattern = movabs_prefix_pattern(old_prefix)
    padded_prefix = new_prefix.b.ljust(old_prefix.bytesize, "/")
    replacement = "#{padded_prefix}/"
    elf.sections.each do |section|
      next if section.header.sh_flags.to_i.nobits?(ELFTools::Constants::SHF::SHF_EXECINSTR)

      section.data.scan(pattern) do
        match = Regexp.last_match
        next if match.nil?

        match.captures.each_with_index do |chunk, index|
          offset = match.begin(index + 1)
          next if offset.nil?

          binary[section.header.sh_offset.to_i + offset, chunk.bytesize] =
            replacement.byteslice(index * MOVABS_OPERAND_BYTESIZE, chunk.bytesize).to_s
        end
      end
    end
  rescue ELFTools::ELFError, IOError
    nil
  end

  # Pads path prefixes with separators to preserve string lengths and suffix
  # offsets. Perl's module paths use compiled-in lengths, so trailing NULs
  # become part of the path. Non-path occurrences cannot use separators:
  # fall back to NUL padding with every occurrence replaced.
  sig { params(string: String, old_prefix: String, new_prefix: String).returns(String) }
  def self.replace_prefix_preserving_length(string, old_prefix, new_prefix)
    padded = string.gsub(%r{#{Regexp.escape(old_prefix)}(?=[:/]|\z)}) do
      padding = "/" * (old_prefix.bytesize - new_prefix.bytesize)
      "#{new_prefix}#{padding}"
    end
    return padded unless padded.include?(old_prefix)

    string.gsub(old_prefix) { new_prefix }.ljust(string.bytesize, NULL_BYTE)
  end
end
