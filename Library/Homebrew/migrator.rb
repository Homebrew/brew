# typed: strict
# frozen_string_literal: true

require "utils/interrupts"

require "lock_file"
require "keg"
require "tab"
require "utils"
require "utils/output"

# Helper class for migrating a formula from an old to a new name.
class Migrator
  extend Utils::Output::Mixin
  include Context
  include Utils::Output::Mixin

  # Error for when a migration is necessary.
  class MigrationNeededError < RuntimeError
    sig { params(oldname: String, newname: String).void }
    def initialize(oldname, newname)
      super <<~EOS
        #{oldname} was renamed to #{newname} and needs to be migrated by running:
          brew migrate #{oldname}
      EOS
    end
  end

  # Error for when the old name's path does not exist.
  class MigratorNoOldpathError < RuntimeError
    sig { params(oldname: String).void }
    def initialize(oldname)
      old_cellar = HOMEBREW_CELLAR/oldname
      super "#{old_cellar} doesn't exist."
    end
  end

  # Error for when a formula is migrated to a different tap without explicitly using its fully-qualified name.
  class MigratorDifferentTapsError < RuntimeError
    sig { params(formula: Formula, oldname: String, tap: T.nilable(Tap)).void }
    def initialize(formula, oldname, tap)
      msg = if tap&.core_tap?
        "Please try to use #{oldname} to refer to the formula.\n"
      elsif tap
        "Please try to use fully-qualified #{tap}/#{oldname} to refer to the formula.\n"
      end

      source_tap = tap || "path or url"
      super <<~EOS
        #{formula.name} from #{formula.tap} is given, but old name #{oldname} was installed from #{source_tap}.
        #{msg}To force migration, run:
          brew migrate --force #{oldname}
      EOS
    end
  end

  # Instance of renamed formula.
  sig { returns(Formula) }
  attr_reader :formula

  # Old name of the formula.
  sig { returns(String) }
  attr_reader :oldname

  # Path to oldname's Cellar.
  sig { returns(Pathname) }
  attr_reader :old_cellar

  # Path to oldname pin.
  sig { returns(Pathname) }
  attr_reader :old_pin_record

  # Path to oldname opt.
  sig { returns(T::Array[Pathname]) }
  attr_reader :old_opt_records

  # Oldname linked kegs.
  sig { returns(T::Array[Keg]) }
  attr_reader :old_linked_kegs

  # Oldname linked kegs that were fully linked.
  sig { returns(T::Array[Keg]) }
  attr_reader :old_full_linked_kegs

  # Tabs from oldname kegs.
  sig { returns(T::Array[Tab]) }
  attr_reader :old_tabs

  # Tap of the old name.
  sig { returns(T.nilable(Tap)) }
  attr_reader :old_tap

  # Resolved path to oldname pin.
  sig { returns(T.nilable(Pathname)) }
  attr_reader :old_pin_link_record

  # New name of the formula.
  sig { returns(String) }
  attr_reader :newname

  # Path to newname Cellar according to new name.
  sig { returns(Pathname) }
  attr_reader :new_cellar

  # True if new Cellar existed at initialization time.
  sig { returns(T::Boolean) }
  attr_reader :new_cellar_existed

  # Path to newname pin.
  sig { returns(Pathname) }
  attr_reader :new_pin_record

  # Path to newname keg that will be linked if old_linked_keg isn't nil.
  sig { returns(T.nilable(Pathname)) }
  attr_reader :new_linked_keg_record

  sig { params(formula: Formula, oldname: String, force: T::Boolean).void }
  def initialize(formula, oldname, force: false)
    @oldname = oldname
    @newname = T.let(formula.name, String)

    @formula = formula
    resolved_old_cellar = HOMEBREW_CELLAR/oldname
    @old_cellar = T.let(resolved_old_cellar, Pathname)
    raise MigratorNoOldpathError, oldname unless old_cellar.exist?

    resolved_old_tabs = old_cellar.subdirs.map { |d| Keg.new(d).tab }
    @old_tabs = T.let(resolved_old_tabs, T::Array[Tab])
    first_tab = old_tabs.first
    @old_tap = T.let(first_tab&.tap, T.nilable(Tap))

    raise MigratorDifferentTapsError.new(formula, oldname, old_tap) if !force && !from_same_tap_user?

    new_cellar = HOMEBREW_CELLAR/formula.name
    @new_cellar = T.let(new_cellar, Pathname)
    @new_cellar_existed = T.let(@new_cellar.exist?, T::Boolean)

    @old_linked_kegs = T.let(linked_old_linked_kegs, T::Array[Keg])
    @old_full_linked_kegs = T.let([], T::Array[Keg])
    @old_opt_records = T.let([], T::Array[Pathname])
    old_linked_kegs.each do |old_linked_keg|
      @old_full_linked_kegs << old_linked_keg if old_linked_keg.linked?
      @old_opt_records << old_linked_keg.opt_record if old_linked_keg.optlinked?
    end
    @new_linked_keg_record = T.let(nil, T.nilable(Pathname))
    unless old_linked_kegs.empty?
      @new_linked_keg_record = HOMEBREW_CELLAR/"#{newname}/#{File.basename(old_linked_kegs.first.to_s)}"
    end

    resolved_old_pin_record = HOMEBREW_PINNED_KEGS/oldname
    @old_pin_record = T.let(resolved_old_pin_record, Pathname)
    new_pin_record = HOMEBREW_PINNED_KEGS/newname
    @new_pin_record = T.let(new_pin_record, Pathname)
    @pinned = T.let(old_pin_record.symlink?, T::Boolean)
    old_pin_link_record = old_pin_record.readlink if old_pin_record.symlink?
    @old_pin_link_record = T.let(old_pin_link_record, T.nilable(Pathname))
  end
end

require_relative "migrator/detection"
require_relative "migrator/directories"
require_relative "migrator/links"
require_relative "migrator/backup"
