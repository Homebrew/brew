# typed: strict
# frozen_string_literal: true

require "compilers"

module OS
  module Linux
    module Keg
      extend T::Helpers

      requires_ancestor { ::Keg }

      module ClassMethods
        # GNU `strings` splits runs at non-ASCII bytes, such as those in a
        # prefix like `/Users/José`, unless asked to keep 8-bit bytes.
        sig { returns(T::Array[String]) }
        def strings_encoding_args
          ["-e", "S"]
        end
      end

      sig {
        params(relocation: ::Keg::Relocation, with_placeholders: T::Boolean,
               files: T.nilable(T::Array[::Pathname])).returns(T::Array[::Pathname])
      }
      def relocate_dynamic_linkage(relocation, with_placeholders: false, files: nil)
        # Patching the dynamic linker of glibc breaks it.
        return [] if name.match? Version.formula_optionally_versioned_regex(:glibc)

        old_prefix, new_prefix = relocation.replacement_pair_for(:prefix)

        candidates = if files
          # Metadata-driven pour: only the files recorded at bottle time carry
          # placeholdered linkage, so skip the whole-keg walk.
          keg_files(files).map { |file| ELFPathname.wrap(file) }
        else
          elf_files
        end

        linkage_files = []
        candidates.each do |file|
          changed = T.let(false, T::Boolean)
          Utils::Path.ensure_writable(file.to_path) do
            changed = change_rpath!(file, old_prefix, new_prefix, with_placeholders:)
          end
          linkage_files << file.relative_path_from(path) if changed
        end
        linkage_files
      end

      sig {
        params(file: ELFShim, old_prefix: T.any(String, Regexp), new_prefix: String,
               with_placeholders: T::Boolean).returns(T::Boolean)
      }
      def change_rpath!(file, old_prefix, new_prefix, with_placeholders: false)
        return false if !file.elf? || !file.dynamic_elf?

        # Skip relocation of files with `protodesc_cold` sections because patchelf.rb seems to break them,
        # but only when bottling (as we don't want to break existing bottles that require relocation).
        # https://github.com/Homebrew/homebrew-core/pull/232490#issuecomment-3161362452
        # Also skip relocation of files with `.bun` sections
        return false if with_placeholders && file.section_names.intersect?(["protodesc_cold", ".bun"])

        updated = {}
        old_rpath = file.rpath
        new_rpath = if old_rpath
          rpath = old_rpath.split(":")
                           .map { |x| x.sub(old_prefix, new_prefix) }
                           .select { |x| x.start_with?(new_prefix, "$ORIGIN") }

          lib_path = "#{new_prefix}/lib"
          rpath << lib_path unless rpath.include? lib_path

          # Add GCC's lib directory (as of GCC 12+) to RPATH when there is existing versioned linkage.
          # This prevents broken linkage when pouring bottles built with an old GCC formula.
          update_gcc_rpaths(rpath)

          rpath.join(":")
        end
        updated[:rpath] = new_rpath if old_rpath != new_rpath

        old_interpreter = file.interpreter
        new_interpreter = if old_interpreter.nil?
          nil
        elsif File.readable? "#{new_prefix}/lib/ld.so"
          "#{new_prefix}/lib/ld.so"
        else
          old_interpreter.sub old_prefix, new_prefix
        end
        updated[:interpreter] = new_interpreter if old_interpreter != new_interpreter
        return false if updated.empty?

        file.patch!(interpreter: updated[:interpreter], rpath: updated[:rpath])
        require_relocation!
        true
      end

      sig { params(options: T::Hash[Symbol, T::Boolean]).returns(T::Array[Symbol]) }
      def detect_cxx_stdlibs(options = {})
        skip_executables = options.fetch(:skip_executables, false)
        results = Set.new
        elf_files.each do |file|
          next unless file.dynamic_elf?
          next if file.binary_executable? && skip_executables

          dylibs = file.dynamically_linked_libraries
          results << :libcxx if dylibs.any? { |s| s.include? "libc++.so" }
          results << :libstdcxx if dylibs.any? { |s| s.include? "libstdc++.so" }
        end
        results.to_a
      end

      sig { returns(T::Array[ELFShim]) }
      def elf_files
        hardlinks = Set.new
        elf_files = []
        path.find do |pn|
          next if pn.symlink? || pn.directory?

          pn = ELFPathname.wrap(pn)
          next if !pn.dylib? && !pn.binary_executable?

          # If we've already processed a file, ignore its hardlinks (which have the
          # same dev ID and inode). This prevents relocations from being performed
          # on a binary more than once.
          next unless hardlinks.add? [pn.stat.dev, pn.stat.ino]

          elf_files << pn
        end
        elf_files
      end

      private

      sig { params(rpath: T::Array[String]).void }
      def update_gcc_rpaths(rpath)
        return if name.match?(Version.formula_optionally_versioned_regex(:gcc))

        rpath.map! { |rp| rp.sub(%r{lib/gcc/\d+$}, "lib/gcc/current") }
      end
    end
  end
end

Keg.singleton_class.prepend(OS::Linux::Keg::ClassMethods)
Keg.prepend(OS::Linux::Keg)
