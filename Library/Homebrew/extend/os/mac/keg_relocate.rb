# typed: strict
# frozen_string_literal: true

require "extend/os/mac/keg/install_names"
require "extend/os/mac/keg/relocation_paths"

module OS
  module Mac
    module Keg
      extend T::Helpers

      requires_ancestor { ::Keg }

      module ClassMethods
        sig { params(file: ::Pathname, string: String).returns(T::Array[String]) }
        def file_linked_libraries(file, string)
          file = MachOPathname.wrap(file)

          # Check dynamic library linkage. Importantly, do not perform for static
          # libraries, which will falsely report "linkage" to themselves.
          # Only the raw load-command names matter: resolving `@rpath` or
          # `@loader_path` references against the live keg turns
          # relocatable-by-construction linkage into absolute build-prefix
          # paths and wrongly pins bottles, while genuinely unplaceholdered
          # names contain the prefix in their raw form already.
          if file.mach_o_executable? || file.dylib? || file.mach_o_bundle?
            file.dynamically_linked_libraries(resolve_variable_references: false).select { |lib| lib.include? string }
          else
            []
          end
        end
      end

      sig {
        params(relocation: ::Keg::Relocation, with_placeholders: T::Boolean,
               files: T.nilable(T::Array[::Pathname])).returns(T::Array[::Pathname])
      }
      def relocate_dynamic_linkage(relocation, with_placeholders: false, files: nil)
        candidates = if files
          # Metadata-driven pour: only the files recorded at bottle time carry
          # placeholdered linkage, so skip the whole-keg walk.
          keg_files(files).map { |file| MachOPathname.wrap(file) }
        else
          mach_o_files
        end

        linkage_files = []
        candidates.each do |file|
          Utils::Path.ensure_writable(file.to_path) do
            modified = T.let(false, T::Boolean)

            if file.dylib? && (dylib_id = file.dylib_id) && (id = relocated_name_for(dylib_id, relocation))
              modified = change_dylib_id(id, file, write: false) || modified
            end

            each_linkage_for(file, :dynamically_linked_libraries) do |old_name|
              new_name = relocated_name_for(old_name, relocation)
              modified = change_install_name(old_name, new_name, file, write: false) || modified if new_name
            end

            each_linkage_for(file, :rpaths) do |old_name|
              new_name = relocated_name_for(old_name, relocation)
              modified = change_rpath(old_name, new_name, file, write: false) || modified if new_name
            end

            next unless modified

            # The edits above only mutated the in-memory Mach-O, so persist
            # them in a single write per file.
            file.save_changes
            linkage_files << file.relative_path_from(path)
          end
        end

        linkage_files
      ensure
        # Every saved file's signature is now broken, so re-sign each exactly
        # once, parallelised across files.
        codesign_patched_binaries(linkage_files.map { path/it }) if linkage_files
      end

      sig { void }
      def fix_dynamic_linkage
        fixed_files = []
        mach_o_files.each do |file|
          Utils::Path.ensure_writable(file.to_path) do
            modified = T.let(false, T::Boolean)

            modified = change_dylib_id(dylib_id_for(file), file, write: false) if file.dylib?

            each_linkage_for(file, :dynamically_linked_libraries) do |bad_name|
              # Don't fix absolute paths unless they are rooted in the build directory.
              new_name = if bad_name.start_with?("/") && !rooted_in_build_directory?(bad_name)
                bad_name
              else
                fixed_name(file, bad_name)
              end
              loader_name = loader_name_for(file, new_name)
              if loader_name != bad_name
                modified = change_install_name(bad_name, loader_name, file,
                                               write: false) || modified
              end
            end

            each_linkage_for(file, :rpaths) do |bad_name|
              new_name = opt_name_for(bad_name)
              loader_name = loader_name_for(file, new_name)
              next if loader_name == bad_name

              modified = change_rpath(bad_name, loader_name, file, write: false) || modified
            end

            # Strip duplicate rpaths and rpaths rooted in the build directory.
            # We do this separately from the rpath relocation above to avoid
            # failing to relocate an rpath whose variable duplicate we deleted.
            each_linkage_for(file, :rpaths, resolve_variable_references: true) do |bad_name|
              next if !rooted_in_build_directory?(bad_name) && file.rpaths.count(bad_name) == 1

              modified = delete_rpath(bad_name, file, write: false) || modified
            end

            next unless modified

            # The edits above only mutated the in-memory Mach-O, so persist
            # them in a single write per file.
            file.save_changes
            fixed_files << file
          end
        end

        super
      ensure
        # Every saved file's signature is now broken, so re-sign each exactly
        # once, parallelised across files.
        codesign_patched_binaries(fixed_files) if fixed_files
      end

      sig { returns(T::Array[MachOShim]) }
      def mach_o_files
        hardlinks = Set.new
        mach_o_files = []
        path.find do |pn|
          next if pn.symlink? || pn.directory?

          pn = MachOPathname.wrap(pn)
          next if !pn.dylib? && !pn.mach_o_bundle? && !pn.mach_o_executable?

          # if we've already processed a file, ignore its hardlinks (which have the same dev ID and inode)
          # this prevents relocations from being performed on a binary more than once
          next unless hardlinks.add? [pn.stat.dev, pn.stat.ino]

          mach_o_files << pn
        end

        mach_o_files
      end
    end
  end
end

Keg.singleton_class.prepend(OS::Mac::Keg::ClassMethods)
Keg.prepend(OS::Mac::Keg)
