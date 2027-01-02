# typed: strict
# frozen_string_literal: true

class Reporter
  sig { void }
  def migrate_tap_migration
    [report[:D], report[:DC], report[:T]].flatten.each do |full_name|
      migrate_tap_entry(full_name)
    end
  end

  sig { params(full_name: String).void }
  def migrate_tap_entry(full_name)
    name = Utils.name_from_full_name(full_name)
    migration_target = tap.tap_migrations[name]
    return if migration_target.nil? # skip if not in tap_migrations list.

    migrated_tap_name = Utils.tap_from_full_name(migration_target)
    new_name = if migrated_tap_name
      new_full_name = migration_target
      new_tap_name = migrated_tap_name
      Utils.name_from_full_name(migration_target)
    elsif migration_target.include?("/")
      new_tap_name = migration_target
      new_full_name = "#{new_tap_name}/#{name}"
      name
    else
      new_tap_name = tap.name
      new_full_name = "#{new_tap_name}/#{migration_target}"
      migration_target
    end

    # This means it is a cask
    if Array(report[:DC]).include? full_name
      migrate_cask_entry(name, new_name, new_tap_name, new_full_name)
      return
    end

    return unless (dir = HOMEBREW_CELLAR/name).exist? # skip if formula is not installed.

    tabs = installed_tabs(dir)
    return if tabs.first&.tap != tap # skip if installed formula is not from this tap.

    new_tap = Tap.fetch(new_tap_name)
    # For formulae migrated to cask: Auto-install cask or provide install instructions.
    # Check if the migration target is a cask (either in homebrew/cask or any other tap)
    if new_tap.core_cask_tap? || new_tap.cask_tokens.intersect?([new_full_name, new_name])
      migrate_formula_to_cask(name, full_name, new_tap, new_tap_name, new_full_name)
    else
      return unless ensure_trusted_tap_installed!(name, new_name, new_tap)

      # update tap for each Tab
      tabs.each { |tab| tab.tap = new_tap }
      tabs.each(&:write)
    end
  end

  private

  sig { params(dir: Pathname).returns(T::Array[Tab]) }
  def installed_tabs(dir)
    dir.subdirs.map { |d| Keg.new(d).tab }
  end

  sig { params(name: String, full_name: String, new_tap: Tap, new_tap_name: String, new_full_name: String).void }
  def migrate_formula_to_cask(name, full_name, new_tap, new_tap_name, new_full_name)
    return unless ensure_trusted_migration_target!(:cask, new_full_name)

    migration_message = if new_tap == tap
      "#{full_name} has been migrated from a formula to a cask."
    else
      "#{name} has been moved to #{new_tap_name}."
    end
    if new_tap.installed? && (HOMEBREW_PREFIX/"Caskroom").directory?
      ohai migration_message
      ohai "brew unlink #{name}"
      system HOMEBREW_BREW_FILE.to_s, "unlink", name
      ohai "brew cleanup"
      system HOMEBREW_BREW_FILE.to_s, "cleanup"
      ohai "brew install --cask #{new_full_name}"
      system HOMEBREW_BREW_FILE.to_s, "install", "--cask", new_full_name
      ohai migration_message, <<~EOS
        The existing keg has been unlinked.
        Please uninstall the formula when convenient by running:
          brew uninstall --formula --force #{name}
      EOS
    else
      ohai migration_message, <<~EOS
        To uninstall the formula and install the cask, run:
          brew uninstall --formula --force #{name}
          brew tap #{new_tap_name}
          brew install --cask #{new_full_name}
      EOS
    end
  end

  sig { params(name: String, new_name: String, new_tap_name: String, new_full_name: String).void }
  def migrate_cask_entry(name, new_name, new_tap_name, new_full_name)
    return unless (HOMEBREW_PREFIX/"Caskroom"/name).exist?

    new_tap = Tap.fetch(new_tap_name)
    return unless ensure_trusted_tap_installed!(name, new_name, new_tap)

    if new_tap.core_cask_tap? || new_tap.cask_tokens.intersect?([new_full_name, new_name])
      cask_tab = Cask::CaskLoader.load_installed_tab(name)
      return if cask_tab.tap != tap

      # Installing an up-to-date cask does not switch its receipt to the new tap.
      return unless ensure_trusted_migration_target!(:cask, new_full_name, reinstall: true)

      # Resolve renames while the receipt still identifies the source migration.
      begin
        if new_name != name
          Cask::Migrator.new(Cask::Cask.new(name), Cask::CaskLoader.load(new_full_name)).migrate
          cask_tab = Cask::CaskLoader.load_installed_tab(new_name)
        end
      rescue => e
        onoe e
        return
      end

      cask_tab.tap = new_tap
      cask_tab.write
      return
    end

    return unless ensure_trusted_migration_target!(:formula, new_full_name)

    ohai "#{name} has been moved to Homebrew.", <<~EOS
      To uninstall the cask, run:
        brew uninstall --cask --force #{name}
    EOS
    return if (HOMEBREW_CELLAR/Utils.name_from_full_name(new_name)).directory?

    ohai "Installing #{new_name}..."
    begin
      system HOMEBREW_BREW_FILE.to_s, "install", "--overwrite", new_full_name
    # Rescue any possible exception types.
    rescue Exception => e # rubocop:disable Lint/RescueException
      if Homebrew::EnvConfig.developer?
        require "utils/backtrace"
        onoe [e.message, Utils::Backtrace.clean(e)].join("\n")
      end
    end
  end
end
