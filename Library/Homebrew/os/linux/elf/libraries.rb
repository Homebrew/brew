# typed: strict
# frozen_string_literal: true

module ELFShim
  class Metadata
    sig { returns(T::Boolean) }
    def pie?
      return false if @dt_flags_1.nil?

      @dt_flags_1.anybits?(DF_1_PIE)
    end

    sig { returns(T::Array[String]) }
    def dylibs
      @dylibs ||= @needed.map { |lib| find_full_lib_path(lib).to_s }
    end

    private

    sig { params(basename: String).returns(::Pathname) }
    def find_full_lib_path(basename)
      basename = ::Pathname.new(basename)
      local_paths = rpath&.split(":")

      # Search for dependencies in the runpath/rpath first
      local_paths&.each do |local_path|
        local_path = OS::Linux::Elf.expand_elf_dst(local_path, "ORIGIN", path.parent)
        candidate = ::Pathname.new(local_path)/basename
        elf_candidate = ELFPathname.wrap(candidate)
        return candidate if candidate.exist? && elf_candidate.elf?
      end

      # Check if DF_1_NODEFLIB is set
      nodeflib_flag = if @dt_flags_1.nil?
        false
      else
        @dt_flags_1.anybits?(DF_1_NODEFLIB)
      end

      linker_library_paths = OS::Linux::Ld.library_paths
      linker_system_dirs = OS::Linux::Ld.system_dirs

      # If DF_1_NODEFLIB is set, exclude any library paths that are subdirectories
      # of the system dirs
      if nodeflib_flag
        linker_library_paths = linker_library_paths.reject do |lib_path|
          linker_system_dirs.any? { |system_dir| Utils::Path.child_of? system_dir, lib_path }
        end
      end

      # If not found, search recursively in the paths listed in ld.so.conf (skipping
      # paths that are subdirectories of the system dirs if DF_1_NODEFLIB is set)
      linker_library_paths.each do |linker_library_path|
        candidate = Pathname(linker_library_path)/basename
        elf_candidate = ELFPathname.wrap(candidate)
        return candidate if candidate.exist? && elf_candidate.elf?
      end

      # If not found, search in the system dirs, unless DF_1_NODEFLIB is set
      unless nodeflib_flag
        linker_system_dirs.each do |linker_system_dir|
          candidate = Pathname(linker_system_dir)/basename
          elf_candidate = ELFPathname.wrap(candidate)
          return candidate if candidate.exist? && elf_candidate.elf?
        end
      end

      basename
    end
  end
end
