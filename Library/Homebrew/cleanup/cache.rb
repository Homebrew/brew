# typed: strict
# frozen_string_literal: true

module Homebrew
  class Cleanup
    sig {
      params(entries:              T.nilable(T::Array[{ path: Pathname, type: T.nilable(Symbol) }]),
             cleanup_unreferenced: T::Boolean).void
    }
    def cleanup_cache(entries = nil, cleanup_unreferenced: true)
      entries ||= cache_files

      entries.each do |entry|
        path = entry[:path]
        next if path == PERIODIC_CLEAN_FILE

        FileUtils.chmod_R 0755, path if self.class.go_cache_directory?(path) && !dry_run?
        next cleanup_path(path) { path.unlink } if self.class.incomplete?(path)

        if self.class.nested_cache?(path)
          # Caches that verify their contents on every read stay safe to reuse
          # between builds, so only prune their old files rather than wiping them.
          if self.class.content_addressed_cache?(path)
            prune_content_addressed_cache(path)
          else
            cleanup_path(path) { FileUtils.rm_rf path }
          end
          next
        end

        if self.class.prune?(path, days)
          remove_cache_entry(path)
          next
        end

        # If we've specified --prune don't do the (expensive) .stale? check.
        next if prune?

        cleanup_path(path) { path.unlink } if self.class.stale?(entry, scrub: scrub?, warned: @warned_untrusted)
      end

      cleanup_unreferenced_downloads if cleanup_unreferenced
    end

    sig { params(path: Pathname).void }
    def prune_content_addressed_cache(path)
      files = Find.find(path.to_s).filter_map do |file|
        file = Pathname(file)
        file if file.file? && (scrub? || self.class.prune?(file, days))
      end
      return if files.empty?

      @disk_cleanup_size += files.sum(&:disk_usage)
      count = Utils.pluralize("file", files.count, include_count: true)
      if dry_run?
        @output.puts "Would prune #{count} from: #{path}"
      else
        @output.puts "Pruning #{count} from: #{path}..."
        files.each(&:unlink)
      end
    end

    sig { params(lockfiles: Pathname).void }
    def cleanup_lockfiles(*lockfiles)
      return if dry_run?

      lockfiles = HOMEBREW_LOCKS.children.select(&:file?) if lockfiles.empty? && HOMEBREW_LOCKS.directory?

      lockfiles.each do |file|
        next unless file.readable?

        File.open(file, File::RDWR | File::NOFOLLOW) do |lockfile|
          next unless lockfile.flock(File::LOCK_EX | File::LOCK_NB)
          next unless File.identical?(file, lockfile)

          file.unlink
        end
      rescue Errno::ELOOP, Errno::ENOENT
        next
      end
    end

    sig { params(rack: T.nilable(Pathname)).void }
    def cleanup_cache_db(rack = nil)
      return if dry_run?

      FileUtils.rm_rf [
        cache/"desc_cache.json",
        cache/"linkage.db",
        cache/"linkage.db.db",
      ]

      CacheStoreDatabase.use(:linkage) do |db|
        break unless db.created?

        db.each_key do |keg|
          keg = T.cast(keg, String)
          next if rack && !keg.start_with?("#{rack}/")
          next if File.directory?(keg)

          LinkageCacheStore.new(
            keg,
            T.cast(db, CacheStoreDatabase[String, T::Hash[String, T.anything]]),
          ).delete!
        end
      end
    end

    private

    sig { params(path: Pathname).void }
    def remove_cache_entry(path)
      if path.file? || path.symlink?
        cleanup_path(path) { path.unlink }
      elsif path.directory? && path.to_s.include?("--")
        cleanup_path(path) { FileUtils.rm_rf path }
      end
    end
  end
end
