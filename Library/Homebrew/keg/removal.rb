# typed: strict
# frozen_string_literal: true

class Keg
  sig { void }
  def remove_linked_keg_record
    linked_keg_record.unlink
    rmdir_if_possible(linked_keg_record.parent)
  end

  sig { params(versioned_aliases: T::Array[String]).void }
  def remove_old_aliases(versioned_aliases: aliases)
    opt = opt_record.parent
    linkedkegs = linked_keg_record.parent

    if (tap = tab.tap)
      bad_tap_opt = opt/tap.user
      FileUtils.rm_rf bad_tap_opt if !bad_tap_opt.symlink? && bad_tap_opt.directory?
    end

    aliases.each do |a|
      # versioned aliases are handled below
      next if a.match?(/.+@./)

      remove_alias_symlink(opt/a, opt_record)
      remove_alias_symlink(linkedkegs/a, linked_keg_record)
    end

    Pathname.glob("#{opt_record}@*").each do |link|
      name = link.basename.to_s
      # Keep an alias this keg owns while its target is still installed.
      # A link that pointed at this keg is removed once that keg is gone.
      next if versioned_aliases.include?(name) && link.exist?

      remove_alias_symlink(link, rack, match_parent: true)
      remove_alias_symlink(linkedkegs/name, rack, match_parent: true)
    end
  end

  sig { void }
  def remove_opt_record
    opt_record.unlink
    rmdir_if_possible(opt_record.parent)
  end

  sig { params(raise_failures: T::Boolean, dry_run: T::Boolean).void }
  def uninstall(raise_failures: false, dry_run: false)
    return if dry_run

    CacheStoreDatabase.use(:linkage) do |db|
      break unless db.created?

      LinkageCacheStore.new(path.to_s,
                            T.cast(db,
                                   CacheStoreDatabase[String, T::Hash[T.any(String, Symbol), T.anything]])).delete!
    end

    # Capture these before we delete the Tab.
    versioned_aliases = rack.subdirs.flat_map { |keg| Keg.new(keg).aliases }
    FileUtils.rm_r(path)
    rmdir_if_possible(path.parent)
    remove_opt_record if optlinked?
    remove_linked_keg_record if linked?
    remove_old_aliases(versioned_aliases:)
    remove_oldname_opt_records
  rescue Errno::EACCES, Errno::ENOTEMPTY
    raise if raise_failures

    odie <<~EOS
      Could not remove #{name} keg! Do so manually:
        sudo rm -rf #{path}
    EOS
  end

  sig { void }
  def ignore_interrupts_and_uninstall!
    Utils::Interrupts.ignore do
      uninstall
    end
  end

  sig { params(verbose: T::Boolean, dry_run: T::Boolean).returns(Integer) }
  def unlink(verbose: false, dry_run: false)
    ObserverPathnameExtension.reset_counts!

    dirs = []

    keg_directories = self.class.keg_link_directories.map { |d| path/d }.select(&:exist?)

    keg_directories.each do |dir|
      dir.find do |src|
        dst = HOMEBREW_PREFIX + relative_path_from(src, path)
        dst.extend(ObserverPathnameExtension)

        unless dst.symlink?
          dirs << dst if dst.directory?
          next
        end

        # check whether the file to be unlinked is from the current keg first
        next if src != resolved_path(dst)

        if dry_run
          puts dst
          Find.prune if src.directory?
          next
        end

        if dst.to_s.match?(INFOFILE_RX)
          Utils::Path.uninstall_info(dst, verbose: ObserverPathnameExtension.verbose?)
        end
        dst.unlink
        Find.prune if src.directory?
      end
    end

    unless dry_run
      remove_old_aliases
      remove_linked_keg_record if linked?
      (dirs - self.class.must_exist_subdirectories).reverse_each { |dir| rmdir_if_possible(dir) }
    end

    ObserverPathnameExtension.n
  end

  sig { void }
  def remove_oldname_opt_records
    oldname_opt_records.reject! do |record|
      next false if resolved_path(record) != path

      record.unlink
      rmdir_if_possible(record.parent)
      true
    end
  end
end
