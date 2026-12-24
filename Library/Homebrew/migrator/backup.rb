# typed: strict
# frozen_string_literal: true

class Migrator
  # Backup everything if errors occur while migrating.
  sig { void }
  def backup_oldname
    unlink_oldname_opt
    unlink_oldname_cellar
    backup_oldname_cellar
    backup_old_tabs

    if pinned? && !old_pin_record.symlink? && (old_pin_link = old_pin_link_record)
      src_oldname = (old_pin_record.dirname/old_pin_link).expand_path
      old_pin_record.make_relative_symlink(src_oldname)
      new_pin_record.delete
    end

    if new_cellar.exist?
      new_cellar.subdirs.each do |d|
        newname_keg = Keg.new(d)
        newname_keg.unlink(verbose: verbose?)
        newname_keg.uninstall unless new_cellar_existed
      end
    end

    return if old_linked_kegs.empty?

    # The keg used to be linked and when we backup everything we restore
    # Cellar/oldname, the target also gets restored, so we are able to
    # create a keg using its old path
    old_full_linked_kegs.each do |old_linked_keg|
      old_linked_keg.link(verbose: verbose?)
    rescue Keg::LinkError
      old_linked_keg.unlink(verbose: verbose?)
      raise
    rescue Keg::AlreadyLinkedError
      old_linked_keg.unlink(verbose: verbose?)
      retry
    end
    (old_linked_kegs - old_full_linked_kegs).each do |old_linked_keg|
      old_linked_keg.optlink(verbose: verbose?)
    end
  end

  sig { void }
  def backup_oldname_cellar
    FileUtils.mv(new_cellar, old_cellar) unless old_cellar.exist?
  end

  sig { void }
  def backup_old_tabs
    old_tabs.each(&:write)
  end

  sig { void }
  def lock
    newname_lock = FormulaLock.new(newname)
    oldname_lock = FormulaLock.new(oldname)
    newname_lock.lock
    oldname_lock.lock
    @newname_lock = T.let(newname_lock, T.nilable(FormulaLock))
    @oldname_lock = T.let(oldname_lock, T.nilable(FormulaLock))
  end

  sig { void }
  def unlock
    @newname_lock&.unlock
    @oldname_lock&.unlock
  end
end
