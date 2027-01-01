# typed: strict
# frozen_string_literal: true

class LinkageChecker
  private

  sig { params(dylib: String).returns(T.nilable(String)) }
  def dylib_to_dep(dylib)
    dylib =~ %r{#{Regexp.escape(HOMEBREW_PREFIX.to_s)}/(?:opt|Cellar)/(#{HOMEBREW_PACKAGE_NAME_REGEX.source})/}o
    Regexp.last_match(1)
  end

  sig { params(rebuild_cache: T::Boolean).void }
  def check_dylibs(rebuild_cache:)
    keg_files_dylibs = nil

    if rebuild_cache
      store.delete!
    else
      keg_files_dylibs = store.fetch(:keg_files_dylibs)
    end

    keg_files_dylibs ||= {}
    keg_files_dylibs_was_empty = keg_files_dylibs.empty?
    if keg_files_dylibs_was_empty
      scan_linked_libraries(keg_files_dylibs)
    end

    checked_dylibs = Set.new

    keg_files_dylibs.each do |file, dylibs|
      file_has_any_rpath_dylibs = T.let(false, T::Boolean)
      dylibs.each do |dylib|
        (@reverse_links[dylib] ||= Set.new) << file

        # Files that link @rpath-prefixed dylibs must include at
        # least one rpath in order to resolve it.
        if !file_has_any_rpath_dylibs && (dylib.start_with? "@rpath/")
          file_has_any_rpath_dylibs = true
          # Cached files are strings, so wrap them to read their rpaths. They may also have been removed since.
          binary = BinaryPathname.wrap(file)
          if binary.exist? && binary.rpaths.empty? && !broken_dylibs_allowed?(file.to_s)
            @files_missing_rpaths << file.to_s
          end
        end

        next unless checked_dylibs.add?(dylib)

        check_dylib(Pathname(file), dylib)
      end
    end

    record_formula_dependencies

    return unless keg_files_dylibs_was_empty

    store.update!(keg_files_dylibs:)
  end

  sig { void }
  def record_formula_dependencies
    if (check_formula_deps = self.check_formula_deps)
      @indirect_deps, @undeclared_deps, @unnecessary_deps,
        @version_conflict_deps, @no_linkage_deps, @unexpected_linkage_deps = check_formula_deps
    end
  end

  sig { params(keg_files_dylibs: T::Hash[T.any(MachOShim, ELFShim), T::Array[String]]).void }
  def scan_linked_libraries(keg_files_dylibs)
    @keg.find do |file|
      next if file.symlink? || file.directory?

      file = begin
        BinaryPathname.wrap(file)
      rescue NotImplementedError
        next
      end

      next if !file.dylib? && !file.binary_executable? && !file.mach_o_bundle?
      next unless file.arch_compatible?(Hardware::CPU.arch)

      # weakly loaded dylibs may not actually exist on disk, so skip them
      # when checking for broken linkage
      keg_files_dylibs[file] =
        file.dynamically_linked_libraries(except: :DYLIB_USE_WEAK_LINK)
    end
  end

  sig { params(file: Pathname, dylib: String).void }
  def check_dylib(file, dylib)
    if dylib.start_with? "@rpath"
      @variable_dylibs << dylib
      return
    elsif dylib.start_with?("@executable_path") && !file.binary_executable?
      @executable_path_dylibs << dylib
      return
    end

    begin
      owner = Keg.for(Pathname(dylib))
    rescue NotAKegError
      @system_dylibs << dylib
    rescue Errno::ENOENT
      # Skip (and don't report) harmless broken links.
      # libgcc_s_* is referenced by programs that use the Java Service Wrapper,
      # and is harmless on x86(_64) machines
      # dyld will fall back to Apple libc++ if LLVM's is not available.
      return if [
        "/usr/lib/libgcc_s_ppc64.1.dylib",
        "/opt/local/lib/libgcc/libgcc_s.1.dylib",
        # TODO: Report linkage with `/usr/lib/libc++.1.dylib` when this link is broken.
        "#{HOMEBREW_PREFIX}/opt/llvm/lib/libc++.1.dylib",
      ].include?(dylib)

      record_broken_linkage(file, dylib)
    else
      tap = owner.tab.tap
      f = if tap.nil? || tap.core_tap?
        owner.name
      else
        "#{tap}/#{owner.name}"
      end
      (@brewed_dylibs[f] ||= Set.new) << dylib
    end
  end

  sig { params(file: Pathname, dylib: String).void }
  def record_broken_linkage(file, dylib)
    if (dep = dylib_to_dep(dylib))
      broken_dep = (@broken_deps[dep] ||= [])
      broken_dep << dylib unless broken_dep.include?(dylib)
    elsif dylib_found_in_shared_cache?(dylib)
      # In macOS Big Sur and later, system libraries do not exist on-disk and instead exist in a cache.
      @system_dylibs << dylib
    elsif !dylib.start_with?("/System/Library/Frameworks/") && !broken_dylibs_allowed?(file.to_s)
      @broken_dylibs << dylib
    end
  end

  sig { params(_dylib: String).returns(T::Boolean) }
  def dylib_found_in_shared_cache?(_dylib)
    false
  end
end
