# typed: strict
# frozen_string_literal: true

require "formulary/installed_json"

module Homebrew
  module DevCmd
    class Bottle
      # The caller holds the keg lock until the original tab and paths are restored.
      sig {
        params(formula: Formula, keg: Keg, tap: Tap, bottle_path: Pathname, tar_path: Pathname, padded: T::Boolean,
               runtime_names: T::Array[String]).returns(BottlingResult)
      }
      def bottle_keg(formula, keg, tap, bottle_path, tar_path, padded:, runtime_names:)
        prefix = HOMEBREW_PREFIX.to_s
        cellar = HOMEBREW_CELLAR.to_s
        binary_relocation_files = T.let([], T::Array[Pathname])
        binary_relocation_diagnostics = T.let([], T::Array[T::Hash[String, T.any(String, Integer)]])

        keg.delete_pyc_files!
        keg.delete_node_gyp_debris!
        keg.strip_node_gyp_addons!
        keg.relativize_prefix_symlinks!
        Formulary::InstalledJSON.store(formula, keg)

        unless args.skip_relocation?
          changed_files, linkage_files = keg.replace_locations_with_placeholders
        end

        [Formula, Keg, Tab, Dependency, Requirement].each(&:clear_cache)

        tab = keg.tab
        original_tab = tab.dup
        prepare_bottle_tab(tab, prefix, changed_files, linkage_files)

        ignores = check_repository_references(keg, formula, bottle_path)

        relocatable = T.let(true, T::Boolean)
        skip_relocation = args.skip_relocation?
        unless skip_relocation
          [relocation_prefix(prefix), cellar, HOMEBREW_LIBRARY.to_s].each do |path|
            relocatable &= !keg_contain?(
              path, keg, ignores, runtime_names,
              binary_relocation_files:, binary_relocation_diagnostics:
            )
          end
          if prefix == "/usr/local"
            relocatable &= usr_local_relocatable?(
              formula, keg, tap, ignores, binary_relocation_files:, binary_relocation_diagnostics:
            )
          end
          skip_relocation = relocatable && !keg.require_relocation?
        end
        tab.padded_prefix = (true if padded && !relocatable)
        tab.binary_relocation_files = args.skip_relocation? ? nil : binary_relocation_files.sort

        write_bottle_metadata(formula, tab, relocatable:)

        keg.consistent_reproducible_symlink_permissions!

        archive_keg(formula, tab, tar_path, bottle_path)
        puts if !relocatable && args.verbose?

        BottlingResult.new(tab:, relocatable:, skip_relocation:, binary_relocation_diagnostics:)
      rescue Interrupt
        Utils::Interrupts.ignore { bottle_path.unlink if bottle_path.exist? }
        raise
      ensure
        restore_keg(keg, original_tab, changed_files)
      end

      private

      sig {
        params(tab: Tab, prefix: String, changed_files: T.nilable(T::Array[Pathname]),
               linkage_files: T.nilable(T::Array[Pathname]))
          .void
      }
      def prepare_bottle_tab(tab, prefix, changed_files, linkage_files)
        tab.built_prefix = prefix if tab.built_prefix
        tab.poured_from_bottle = false
        tab.time = nil
        tab.changed_files = changed_files&.dup
        tab.linkage_files = linkage_files&.sort
      end

      sig { params(keg: Keg, original_tab: T.nilable(Tab), changed_files: T.nilable(T::Array[Pathname])).void }
      def restore_keg(keg, original_tab, changed_files)
        Utils::Interrupts.ignore do
          original_tab&.write
          keg.replace_placeholders_with_locations(changed_files) if changed_files
        end
      end

      sig { params(prefix: String).returns(String) }
      def relocation_prefix(prefix)
        return prefix if prefix != "/usr/local"

        "#{prefix}/opt"
      end

      sig { params(keg: Keg, formula: Formula, bottle_path: Pathname).returns(T::Array[Regexp]) }
      def check_repository_references(keg, formula, bottle_path)
        ohai "Detecting if #{bottle_path.basename} is relocatable..." if keg.disk_usage > 1 * 1024 * 1024

        # Ignore matches to source code, which is not required at run time.
        # These matches may be caused by debugging symbols.
        ignores = [%r{/include/|\.(?:c|cc|cpp|h|hpp)$}]

        # Add additional workarounds to ignore
        ignores += formula_ignores(formula)

        is_prefix_repository = HOMEBREW_PREFIX == HOMEBREW_REPOSITORY
        repository_reference = (is_prefix_repository ? HOMEBREW_LIBRARY : HOMEBREW_REPOSITORY).to_s
        if keg_contain?(repository_reference, keg, ignores + ALLOWABLE_HOMEBREW_REPOSITORY_LINKS)
          odie "Bottle contains non-relocatable reference to #{repository_reference}!"
        end

        ignores
      end

      sig {
        params(formula: Formula, keg: Keg, tap: Tap, ignores: T::Array[Regexp],
               binary_relocation_files: T::Array[Pathname],
               binary_relocation_diagnostics: T::Array[T::Hash[String, T.any(String, Integer)]])
          .returns(T::Boolean)
      }
      def usr_local_relocatable?(formula, keg, tap, ignores, binary_relocation_files:, binary_relocation_diagnostics:)
        prefix = HOMEBREW_PREFIX.to_s
        relocatable = !keg_contain_absolute_symlink_starting_with?(prefix, keg)
        paths = if tap.disabled_new_usr_local_relocation_formulae.exclude?(formula.name)
          keg.new_usr_local_replacement_pairs.values.map { it.fetch(:old) }
        else
          ["#{prefix}/etc", "#{prefix}/var", "#{prefix}/share/vim"]
        end
        paths.each do |path|
          relocatable = false if keg_contain?(
            path, keg, ignores,
            binary_relocation_files:, binary_relocation_diagnostics:
          )
        end
        relocatable
      end

      sig { params(formula: Formula, tab: Tab, relocatable: T::Boolean).void }
      def write_bottle_metadata(formula, tab, relocatable:)
        if args.only_json_tab?
          tab.changed_files&.delete(Pathname.new(AbstractTab::FILENAME))
          tab.tabfile&.unlink
        else
          tab.bottle_relocatable = relocatable
          tab.write
        end

        SBOM.create(formula, tab).write(bottling: true)
      end

      sig { params(formula: Formula, tab: Tab, tar_path: Pathname, bottle_path: Pathname).void }
      def archive_keg(formula, tab, tar_path, bottle_path)
        cd HOMEBREW_CELLAR.to_s do
          sudo_purge
          # Tar then gzip for reproducible bottles.
          # GNU tar fails to create a bottle if modification time is unsigned integer
          # (i.e. before 1970)
          time_at_epoch = Time.at(1)
          tab_source_modified_time = [time_at_epoch, tab.source_modified_time].max
          tar_mtime = tab_source_modified_time.strftime("%Y-%m-%d %H:%M:%S")
          tar, tar_args = setup_tar_and_args!(tar_mtime, default_tar: formula.name == "gnu-tar")
          SystemCommand.safe_system tar, "--create", "--numeric-owner",
                                    args: [*tar_args, "--file", tar_path,
                                           "#{formula.name}/#{formula.pkg_version}"]
          sudo_purge
          # Set filename as it affects the tarball checksum.
          relocatable_tar_path = "#{formula}-bottle.tar"
          mv tar_path, relocatable_tar_path
          # Use gzip, faster to compress than bzip2, faster to uncompress than bzip2
          # or an uncompressed tarball (and more bandwidth friendly).
          Utils::Gzip.compress_with_options(relocatable_tar_path,
                                            mtime:     tab.source_modified_time,
                                            orig_name: relocatable_tar_path,
                                            output:    bottle_path)
          sudo_purge
        end
      end
    end
  end
end
