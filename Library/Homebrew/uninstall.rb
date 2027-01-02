# typed: strict
# frozen_string_literal: true

require "utils/text"

require "dependents_message"
require "installed_dependents"
require "utils/output"

module Homebrew
  # Helper module for uninstalling kegs.
  module Uninstall
    extend ::Utils::Output::Mixin

    sig {
      params(
        kegs_by_rack:        T::Hash[Pathname, T::Array[Keg]],
        casks:               T::Array[Cask::Cask],
        force:               T::Boolean,
        ignore_dependencies: T::Boolean,
        named_args:          T::Array[String],
        dry_run:             T::Boolean,
      ).returns(T.nilable(T::Array[Keg]))
    }
    def self.uninstall_kegs(kegs_by_rack, casks: [], force: false, ignore_dependencies: false, named_args: [],
                            dry_run: false)
      kegs_to_uninstall = []
      handle_unsatisfied_dependents(kegs_by_rack, casks:, ignore_dependencies:, named_args:, dry_run:)
      return if Homebrew.failed?

      kegs_by_rack.each do |rack, kegs|
        if force
          if rack.directory?
            puts "Uninstalling #{rack.basename}... (#{rack.abv})" unless dry_run
            kegs.each { |keg| uninstall_keg(keg, kegs_to_uninstall, dry_run:) }
          end
          rm_pin rack unless dry_run
          next
        end

        uninstall_unpinned_kegs(kegs_to_uninstall, rack, kegs, dry_run:)
      end
      kegs_to_uninstall
    ensure
      remove_broken_cellar_symlinks unless dry_run
    end

    sig { params(kegs_to_uninstall: T::Array[Keg], rack: Pathname, kegs: T::Array[Keg], dry_run: T::Boolean).void }
    private_class_method def self.uninstall_unpinned_kegs(kegs_to_uninstall, rack, kegs, dry_run:)
      kegs.each do |keg|
        pinned_name = begin
          formula = Formulary.from_rack(rack)
          formula.full_name if formula.pinned?
        rescue
          keg.name if (HOMEBREW_PINNED_KEGS/keg.name).symlink?
        end
        if pinned_name
          onoe "#{pinned_name} is pinned. You must unpin it to uninstall."
          break # exit keg loop and move on to next rack
        end

        keg.lock do
          puts "Uninstalling #{keg}... (#{keg.abv})" unless dry_run
          uninstall_keg(keg, kegs_to_uninstall, dry_run:)
          # Only after the last keg, so versions about to be uninstalled aren't listed.
          report_remaining_files(keg, formula) if !dry_run && keg == kegs.last
        end
      end
    end

    sig { void }
    private_class_method def self.remove_broken_cellar_symlinks
      # If we delete Cellar/newname, then Cellar/oldname symlink
      # can become broken and we have to remove it.
      return unless HOMEBREW_CELLAR.directory?

      HOMEBREW_CELLAR.children.each do |rack|
        rack.unlink if rack.symlink? && !Utils::Path.resolved_path_exists?(rack)
      end
    end

    sig { params(keg: Keg, kegs_to_uninstall: T::Array[Keg], dry_run: T::Boolean).void }
    def self.uninstall_keg(keg, kegs_to_uninstall, dry_run:)
      puts "Would uninstall #{keg.name} #{keg.version}" if dry_run
      kegs_to_uninstall << keg
      keg.unlink(dry_run:)
      keg.uninstall(dry_run:)
    end
    private_class_method :uninstall_keg

    sig { params(keg: Keg, formula: T.nilable(Formula)).void }
    def self.report_remaining_files(keg, formula)
      rack = keg.rack
      rm_pin rack

      if rack.directory?
        kegs = rack.subdirs.map { |prefix| Keg.new(prefix) }
        versions = kegs.sort_by(&:scheme_and_version).map(&:version)
        verb = versions.one? ? "is" : "are"
        puts <<~EOS
          #{keg.name} #{Utils::Text.to_sentence(versions)} #{verb} still installed.
          To remove all versions, run:
            brew uninstall --force #{keg.name}
        EOS
      end

      return unless formula

      report_configuration_files(formula)
    end
    private_class_method :report_remaining_files

    sig { params(formula: Formula).void }
    private_class_method def self.report_configuration_files(formula)
      paths = formula.pkgetc.find.map(&:to_s) if formula.pkgetc.exist?
      warn_about_config_files(paths, "The following #{formula.name} configuration files") if paths.present?

      unversioned_name = formula.name.gsub(/@.+$/, "")
      maybe_paths = Dir.glob("#{formula.etc}/#{unversioned_name}*")
      excluded_names = if Homebrew::EnvConfig.no_install_from_api?
        Formula.names
      else
        Homebrew::API.formula_names
      end.to_set
      maybe_paths.reject! do |path|
        # Remove extension only if a file
        # (e.g. directory with name "openssl@1.1" will be trimmed to "openssl@1")
        excluded_names.include?(File.directory?(path) ? File.basename(path) : File.basename(path, ".*"))
      end
      maybe_paths -= paths if paths.present?
      return if maybe_paths.blank?

      warn_about_config_files(maybe_paths, "The following may be #{formula.name} configuration files and")
    end

    sig { params(paths: T::Array[String], description: String).void }
    def self.warn_about_config_files(paths, description)
      puts
      paths_list = paths.sort.uniq.join("\n  ")
      opoo <<~EOS
        #{description} have not been removed.
        If desired, remove them manually with `rm -rf`:
          #{paths_list}
      EOS
    end
    private_class_method :warn_about_config_files

    sig { params(rack: Pathname).void }
    def self.rm_pin(rack)
      Formulary.from_rack(rack).unpin
    rescue
      pin = HOMEBREW_PINNED_KEGS/rack.basename
      return if pin.exist? || !pin.symlink?

      pin.unlink
      Utils::Path.rmdir_if_possible(HOMEBREW_PINNED_KEGS)
    end

    sig {
      params(
        kegs_by_rack:        T::Hash[Pathname, T::Array[Keg]],
        casks:               T::Array[Cask::Cask],
        ignore_dependencies: T::Boolean,
        named_args:          T::Array[String],
        dry_run:             T::Boolean,
      ).void
    }
    def self.handle_unsatisfied_dependents(kegs_by_rack, casks: [], ignore_dependencies: false, named_args: [],
                                           dry_run: false)
      return if ignore_dependencies

      all_kegs = kegs_by_rack.values.flatten(1)
      # A formula that is uninstalled too does not keep the dependencies it declares.
      keg_names = all_kegs.map(&:name)
      remaining_formulae = Formula.installed.reject { |f| keg_names.intersect?(f.possible_names) }
      InstalledDependents.prune_stale_dependencies(remaining_formulae, dry_run:, removed_names: keg_names)
      check_for_dependents!(all_kegs, casks:, named_args:)
    rescue MethodDeprecatedError
      # Silently ignore deprecations when uninstalling.
      nil
    end

    sig { params(kegs: T::Array[Keg], casks: T::Array[Cask::Cask], named_args: T::Array[String]).returns(T::Boolean) }
    def self.check_for_dependents!(kegs, casks: [], named_args: [])
      if (result = InstalledDependents.find_some_installed_dependents(kegs, casks:))
        required_kegs, dependents = result
        keg_names = required_kegs.to_h { |keg| [keg.name, keg.name] }
        commands = InstalledDependents.commands_to_drop_dependencies(keg_names, required_by: dependents)
        DependentsMessage.new(required_kegs, dependents, named_args:, commands:).output
      elsif (result = InstalledDependents.find_installed_build_dependents(kegs))
        DependentsMessage.new(*result, named_args:, build: true).output
      else
        return false
      end
      true
    end
  end
end
