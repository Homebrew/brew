# typed: strict
# frozen_string_literal: true

module Homebrew
  class Cleanup
    sig { returns(T::Array[Keg]) }
    def unremovable_kegs
      @unremovable_kegs ||= T.let([], T.nilable(T::Array[Keg]))
    end

    sig {
      params(paths: T::Array[Pathname], type: T.nilable(Symbol))
        .returns(T::Array[{ path: Pathname, type: T.nilable(Symbol) }])
    }
    def cache_entries(paths, type:)
      paths.map { |path| { path:, type: } }
    end

    sig {
      params(paths: T::Array[Pathname], type: T.nilable(Symbol), cleanup_unreferenced: T::Boolean).void
    }
    def cleanup_cache_entries(paths, type:, cleanup_unreferenced: true)
      cleanup_cache(cache_entries(paths, type:), cleanup_unreferenced:)
    end

    # Returns the cached `<formula>--<version>` and
    # `<formula>_bottle_manifest--<version>` downloads for a formula. Globbing
    # these per formula rescans the entire cache each time, which is quadratic
    # for `brew cleanup`, so index the cache by name prefix once instead.
    sig { params(formula: Formula).returns(T::Array[Pathname]) }
    def formula_cache_paths(formula)
      return [] unless cache.directory?

      index = @formula_cache_paths ||= cache.children.each_with_object({}) do |path, hash|
        prefix, separator, = path.basename.to_s.partition("--")
        next if prefix.start_with?(".") || separator.empty?

        (hash[prefix] ||= []) << path
      end

      [*index.fetch(formula.name, []), *index.fetch("#{formula.name}_bottle_manifest", [])].sort
    end

    sig {
      params(formula: Formula, quiet: T::Boolean, ds_store: T::Boolean, cache_db: T::Boolean,
             cleanup_unreferenced: T::Boolean).void
    }
    def cleanup_formula(formula, quiet: false, ds_store: true, cache_db: true, cleanup_unreferenced: true)
      formula.eligible_kegs_for_cleanup(quiet:)
             .each { |keg| cleanup_keg(keg) }
      cleanup_cache_entries(formula_cache_paths(formula), type: nil, cleanup_unreferenced:)
      rm_ds_store([formula.rack]) if ds_store
      cleanup_cache_db(formula.rack) if cache_db
      cleanup_lockfiles(FormulaLock.new(formula.name).path)
    end

    sig { params(cask: Cask::Cask, ds_store: T::Boolean, cleanup_unreferenced: T::Boolean).void }
    def cleanup_cask(cask, ds_store: true, cleanup_unreferenced: true)
      cleanup_cache_entries(Pathname.glob(cache/"Cask/#{cask.token}--*"), type: :cask, cleanup_unreferenced:)
      rm_ds_store([cask.caskroom_path]) if ds_store
      cleanup_lockfiles(CaskLock.new(cask.token).path)
    end

    sig { params(keg: Keg).void }
    def cleanup_keg(keg)
      cleanup_path(Pathname.new(keg)) { keg.uninstall(raise_failures: true) }
    rescue Errno::EACCES, Errno::ENOTEMPTY => e
      opoo e.message
      unremovable_kegs << keg
    end

    sig { void }
    def cleanup_logs
      return unless HOMEBREW_LOGS.directory?

      logs_days = [days, CLEANUP_DEFAULT_DAYS].min

      HOMEBREW_LOGS.subdirs.each do |dir|
        cleanup_path(dir) { FileUtils.rm_r(dir) } if self.class.prune?(dir, logs_days)
      end
    end

    sig { void }
    def cleanup_temp_staging
      [HOMEBREW_TEMP_CELLAR, HOMEBREW_TEMP_CASKROOM].each do |temp_dir|
        next unless temp_dir.directory?

        temp_dir.each_child do |child|
          cleanup_path(child) { FileUtils.rm_r(child) }
        rescue Errno::EACCES, Errno::ENOTEMPTY => e
          opoo e.message
        end
      end
    end

    sig { void }
    def cleanup_reinstall_kegs
      return unless HOMEBREW_CELLAR.directory?

      HOMEBREW_CELLAR.glob("*/*.reinstall").each do |reinstall_keg|
        cleanup_path(reinstall_keg) { FileUtils.rm_r(reinstall_keg) }
      end
    end
  end
end
