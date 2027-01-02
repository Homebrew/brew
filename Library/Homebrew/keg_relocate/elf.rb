# typed: strict
# frozen_string_literal: true

class Keg
  # Runs of at least four printable bytes, as `strings` reports by default.
  PRINTABLE_RUN_REGEX = /[\t\x20-\x7e]{4,}/n
  private_constant :PRINTABLE_RUN_REGEX

  # Build tools leave dead prefix strings in ELF files: Meson's install-time
  # RPATH fixer overwrites the build RPATH with the shorter install RPATH
  # without clearing the rest of the old string, and patchelf moves the
  # dynamic string table or interpreter when growing them, leaving the old
  # copy behind. A whole-file `strings` scan still finds those bytes and
  # wrongly pins bottles whose live linkage is fully placeholdered. ELF files
  # are therefore scanned by structure rather than as a whole: the interpreter the
  # loader uses, the dynamic strings the loader references and the contents of
  # the remaining sections. Bytes outside every section and unreferenced
  # entries in loader-owned string tables are never candidates.
  #
  # This deliberately errs towards relocatability (design decision 11 in
  # `plans/relocatable-bottles.md`): a wrongly pinned bottle forces source
  # builds for every non-default-prefix user, whereas a wrongly accepted one
  # surfaces as a per-formula bug report and fix.
  #
  # Returns nil, so that the whole file is scanned instead, for files that are
  # not ELF, cannot name their sections or whose tables are truncated.
  sig { params(file: Pathname, string: String).returns(T.nilable(T::Array[[String, String]])) }
  def self.elf_relocation_strings(file, string)
    require "os/linux/elf"
    elf_path = Pathname.new(file.to_s)
    return unless T.cast(elf_path.extend(ELFShim), ELFShim).elf?

    require "elftools"
    require "strscan"

    stream = file.open("rb")
    begin
      elf = ELFTools::ELFFile.new(stream)
      # A file may legally keep section headers while `e_shstrndx` is
      # `SHN_UNDEF` (no section-name table); sections cannot be told apart
      # without names.
      return unless elf.section_name_table.is_a?(ELFTools::Sections::StrTabSection)

      strings = T.let([], T::Array[[Integer, String]])

      string_table_range = collect_elf_strings(stream, elf, strings)

      # Everything else the program itself can reach: the contents of the
      # remaining sections. Loader-owned string regions are covered above and
      # bytes outside every section are deliberately excluded from relocation.
      movabs = movabs_prefix_pattern(string) if elf.header.e_machine.to_i == ELFTools::Constants::EM::EM_X86_64
      elf.sections.each do |section|
        header = section.header
        # SHT_NOBITS sections (e.g. `.bss`) occupy no file bytes.
        next if header.sh_type.to_i == ELFTools::Constants::SHT::SHT_NOBITS
        next if header.sh_size.to_i.zero?
        next if [".dynstr", ".interp"].include?(section.name)

        section_start = header.sh_offset.to_i
        next if string_table_range&.cover?(section_start)

        data = section.data
        # The patcher can reconstruct the prefix and trailing slash from instruction operands.
        if movabs && header.sh_flags.to_i.anybits?(ELFTools::Constants::SHF::SHF_EXECINSTR) &&
           (offset = data.index(movabs))
          strings << [section_start + offset, "#{string}/"]
        end

        # Cheap pre-check before extracting every printable run.
        next unless data.include?(string)

        append_printable_runs(strings, data, section_start)
      end

      utf8_relocation_strings(strings)
    ensure
      stream.close
    end
  rescue ELFTools::ELFError, IOError, SystemCallError
    # Not valid ELF, or program, section or dynamic tables truncated or
    # pointing outside the file mid-parse (Linux raises `Errno::EINVAL`
    # for the resulting seek where macOS returns EOF).
    nil
  end

  sig {
    params(stream: File, elf: ELFTools::ELFFile, strings: T::Array[[Integer, String]])
      .returns(T.nilable(T::Range[Integer]))
  }
  private_class_method def self.collect_elf_strings(stream, elf, strings)
    if (interp = elf.segment_by_type(:interp))
      strings << [interp.header.p_offset.to_i, interp.interp_name]
    end

    return unless (references = elf_dynamic_string_references(elf))

    # A referenced string runs from its offset to the terminating NUL,
    # so a suffix-merged reference to the interior `libfoo.so` of
    # `/old/prefix/libfoo.so` never yields the dead prefix before it.
    references.offsets.each do |offset|
      stream.pos = offset
      next unless (referenced = stream.gets("\0"))

      strings << [offset, referenced.delete_suffix("\0")]
    end

    references.string_table_range
  end

  sig { params(strings: T::Array[[Integer, String]], data: String, section_start: Integer).void }
  private_class_method def self.append_printable_runs(strings, data, section_start)
    scanner = StringScanner.new(data)
    while scanner.skip_until(PRINTABLE_RUN_REGEX)
      run = scanner.matched
      strings << [section_start + scanner.pos - run.bytesize, run]
    end
  end

  sig { params(strings: T::Array[[Integer, String]]).returns(T::Array[[String, String]]) }
  private_class_method def self.utf8_relocation_strings(strings)
    strings.filter_map do |offset, match|
      match.force_encoding(Encoding::UTF_8)
      next unless match.valid_encoding?

      [offset.to_s(16), match]
    end
  end

  class DynamicStringReferences < T::Struct
    # The file range of the dynamic string table, when its size is known.
    const :string_table_range, T.nilable(T::Range[Integer])
    # Absolute file offsets of the strings the loader references in it.
    const :offsets, T::Array[Integer]
  end

  # The strings the dynamic loader references in the file's dynamic string
  # table, or nil without a dynamic segment or string table.
  sig { params(elf: ELFTools::ELFFile).returns(T.nilable(DynamicStringReferences)) }
  def self.elf_dynamic_string_references(elf)
    dynamic = elf.segment_by_type(:dynamic)
    return if dynamic.nil?

    # Dynamic tags whose value is an offset into the dynamic string table,
    # i.e. the strings the loader can actually see.
    string_tags = [
      ELFTools::Constants::DT::DT_NEEDED,
      ELFTools::Constants::DT::DT_SONAME,
      ELFTools::Constants::DT::DT_RPATH,
      ELFTools::Constants::DT::DT_RUNPATH,
      ELFTools::Constants::DT::DT_AUXILIARY,
      # elftools 1.3.1 mislabels `DT_USED` (0x7ffffffe) as `DT_FILTER`;
      # both hold string-table offsets, so keep the mislabelled value
      # and add the ELF ABI's real `DT_FILTER`.
      ELFTools::Constants::DT::DT_FILTER,
      0x7fffffff, # DT_FILTER
      ELFTools::Constants::DT::DT_AUDIT,
      ELFTools::Constants::DT::DT_DEPAUDIT,
      ELFTools::Constants::DT::DT_CONFIG,
    ]
    string_table_vaddr = T.let(nil, T.nilable(Integer))
    string_table_size = T.let(nil, T.nilable(Integer))
    string_offsets = []
    dynamic.tags.each do |tag|
      case tag.header.d_tag.to_i
      when ELFTools::Constants::DT::DT_STRTAB then string_table_vaddr = tag.header.d_val.to_i
      when ELFTools::Constants::DT::DT_STRSZ then string_table_size = tag.header.d_val.to_i
      when *string_tags then string_offsets << tag.header.d_val.to_i
      end
    end
    return if string_table_vaddr.nil?

    string_table_offset = elf.offset_from_vma(string_table_vaddr)
    return if string_table_offset.nil?

    # Dynamic symbol names are loader-visible strings in the same table,
    # referenced by `.dynsym` `st_name` rather than by dynamic tags. Version
    # table strings also index the table but hold version names, never
    # paths, so they are not collected.
    elf.sections_by_type(ELFTools::Constants::SHT::SHT_DYNSYM).each do |section|
      section.symbols.each do |symbol|
        name_offset = symbol.header.st_name.to_i
        string_offsets << name_offset unless name_offset.zero?
      end
    end

    string_table_range = string_table_offset...(string_table_offset + string_table_size) if string_table_size
    DynamicStringReferences.new(string_table_range:,
                                offsets:            string_offsets.uniq.map { |offset| string_table_offset + offset })
  end
end
