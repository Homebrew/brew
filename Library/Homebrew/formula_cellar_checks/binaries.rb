# typed: strict
# frozen_string_literal: true

module FormulaCellarChecks
  sig { params(formula: Formula).returns(T.nilable(String)) }
  def check_cpuid_instruction(formula)
    # Checking for `cpuid` only makes sense on Intel:
    # https://en.wikipedia.org/wiki/CPUID
    return unless Hardware::CPU.intel?

    source = Formulary.keg_formula_path(formula.prefix, formula.name)
    source = formula.path if source.extname == ".json"
    return unless source.file?
    return unless source.read.include?("ENV.runtime_cpu_detection")
    return if formula.tap&.audit_exception(:no_cpuid_allowlist, formula.name)

    objdump = preferred_objdump

    unless objdump
      return <<~EOS
        No `objdump` found, so cannot check for a `cpuid` instruction. Install `objdump` with
          brew install binutils
      EOS
    end

    keg = Keg.new(formula.prefix)
    return if keg.binary_executable_or_library_files.any? do |file|
      cpuid_instruction?(file, objdump)
    end

    check_cpuid_in_libraries(formula, objdump)
  end

  sig { params(formula: Formula).returns(T.nilable(String)) }
  def check_binary_arches(formula)
    return unless formula.prefix.directory?

    compatible_universal_binaries, mismatches = partition_binary_arches(formula)
    return if compatible_universal_binaries.empty? && mismatches.empty?

    formula_tap = formula.tap
    universal_binaries_expected = universal_binaries_expected?(formula, formula_tap)

    mismatches_expected = formula_tap.nil? ||
                          formula_tap.audit_exception(:mismatched_binary_allowlist, formula.name)
    mismatches_expected = [mismatches_expected] if mismatches_expected.is_a?(String)
    if mismatches_expected.is_a?(Array)
      glob_flags = File::FNM_DOTMATCH | File::FNM_EXTGLOB | File::FNM_PATHNAME
      mismatches.delete_if do |file, _arch|
        mismatches_expected.any? { |pattern| file.fnmatch?("#{formula.prefix.realpath}/#{pattern}", glob_flags) }
      end
      mismatches_expected = false
    end

    s = ""

    if mismatches.present? && !mismatches_expected
      mismatch_list = mismatches.map { |m| "#{m.first}\t(#{m.last})" } * "\n  "
      s += <<~EOS
        Binaries built for a non-native architecture were installed into #{formula}'s prefix.
        The offending files are:
          #{mismatch_list}
      EOS
    end

    if compatible_universal_binaries.present? && !universal_binaries_expected
      s += <<~EOS
        Unexpected universal binaries were found.
        The offending files are:
          #{compatible_universal_binaries.keys.join("\n  ")}
      EOS
    end

    s.presence
  end

  private

  sig { params(formula: Formula, objdump: Pathname).returns(T.nilable(String)) }
  def check_cpuid_in_libraries(formula, objdump)
    hardlinks = Set.new
    return if formula.lib.directory? && formula.lib.find.any? do |pn|
      next false if pn.symlink? || pn.directory? || pn.extname != ".a"
      next false unless hardlinks.add? [pn.stat.dev, pn.stat.ino]

      cpuid_instruction?(pn, objdump)
    end

    "No `cpuid` instruction detected. #{formula} should not use `ENV.runtime_cpu_detection`."
  end

  sig { params(formula: Formula).returns([T::Hash[Pathname, Symbol], T::Hash[Pathname, Symbol]]) }
  def partition_binary_arches(formula)
    keg = Keg.new(formula.prefix)
    mismatches = {}
    keg.binary_executable_or_library_files.each do |file|
      next if !file.is_a?(MachOShim) && !file.is_a?(ELFShim)

      farch = file.arch
      mismatches[file] = farch if farch != Hardware::CPU.arch
    end

    compatible_universal_binaries, mismatches = mismatches.partition do |file, arch|
      arch == :universal && file.archs.include?(Hardware::CPU.arch)
    end
    # To prevent transformation into nested arrays
    compatible_universal_binaries = compatible_universal_binaries.to_h
    mismatches = mismatches.to_h
    [compatible_universal_binaries, mismatches]
  end

  sig { returns(T.nilable(Pathname)) }
  def preferred_objdump
    # macOS `objdump` is a bit slow, so we prioritise llvm's `llvm-objdump` (~5.7x faster)
    # or binutils' `objdump` (~1.8x faster) if they are installed.
    if Utils::Path.formula_any_version_installed?("llvm")
      return Utils::Path.formula_opt_bin("llvm")/"llvm-objdump"
    elsif Utils::Path.formula_any_version_installed?("binutils")
      return Utils::Path.formula_opt_bin("binutils")/"objdump"
    end

    which("objdump") || which("objdump", ORIGINAL_PATHS)
  end

  sig { params(formula: Formula, formula_tap: T.nilable(Tap)).returns(T::Boolean) }
  def universal_binaries_expected?(formula, formula_tap)
    return true unless formula_tap&.core_tap?

    # Apply audit exception to versioned formulae too from the unversioned name.
    formula_name = formula.unversioned_formula_name || formula.name
    !!formula_tap.audit_exception(:universal_binary_allowlist, formula_name)
  end

  sig { params(file: T.any(Pathname, String), objdump: Pathname).returns(T::Boolean) }
  def cpuid_instruction?(file, objdump)
    @instruction_column_index ||= T.let({}, T.nilable(T::Hash[Pathname, Integer]))
    instruction_column_index_objdump = @instruction_column_index[objdump] ||= begin
      objdump_version = Utils.popen_read(objdump, "--version")

      if objdump_version.include?("LLVM")
        1 # `llvm-objdump` or macOS `objdump`
      else
        2 # GNU Binutils `objdump`
      end
    end

    has_cpuid_instruction = T.let(false, T::Boolean)
    Utils.popen_read(objdump, "--disassemble", file) do |io|
      until io.eof?
        instruction = io.readline.split("\t")[instruction_column_index_objdump]&.strip
        has_cpuid_instruction = instruction == "cpuid" if instruction.present?
        break if has_cpuid_instruction
      end
    end

    has_cpuid_instruction
  end
end
