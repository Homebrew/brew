# typed: strict
# frozen_string_literal: true

require "utils/text"
require "version_change"

require "reinstall"
require "formula_installer"
require "download_queue"
require "development_tools"
require "messages"
require "cleanup"
require "utils/topological_hash"
require "utils/output"
require "upgrade/dependents"
require "upgrade/installer"
require "upgrade/installers"
require "upgrade/linkage"
require "upgrade/upgrade_dependents"

module Homebrew
  # Helper functions for upgrading formulae.
  module Upgrade
    extend Utils::Output::Mixin

    class Dependents < T::Struct
      const :upgradeable, T::Array[Formula]
      const :pinned, T::Array[Formula]
      const :skipped, T::Array[Formula]
    end

    # The installed version used in upgrade summaries, preferring the active opt link.
    sig { params(formula: Formula).returns(T.nilable(PkgVersion)) }
    def self.installed_version(formula)
      if formula.optlinked? && (formula.opt_prefix/AbstractTab::FILENAME).file?
        Keg.new(formula.opt_prefix).version
      else
        formula.installed_kegs.filter_map { |keg| keg.version if (keg/AbstractTab::FILENAME).file? }.max
      end
    end

    # Describe a formula's version change for an upgrade summary.
    sig { params(formula: Formula, size: T.nilable(String)).returns(VersionChange) }
    def self.formula_version_change(formula, size: nil)
      current_version = installed_version(formula)
      old_version = current_version.to_s if current_version && current_version != formula.pkg_version
      VersionChange.new(name: formula.full_specified_name, old_version:, new_version: formula.pkg_version.to_s,
                        size:)
    end

    sig {
      params(formula_installers: T::Array[FormulaInstaller], dry_run: T::Boolean, verbose: T::Boolean,
             fetch: T::Boolean, cleanup: T::Boolean,
             skip_formula_names: T::Array[String]).returns(T::Array[FormulaInstaller])
    }
    def self.upgrade_formulae(formula_installers, dry_run: false, verbose: false, fetch: true, cleanup: true,
                              skip_formula_names: [])
      valid_formula_installers = if dry_run || !fetch
        formula_installers
      else
        Install.fetch_formulae(formula_installers)
      end
      dependency_summary = { install: [], upgrade: [] } if dry_run

      upgraded_formula_installers = valid_formula_installers.select do |fi|
        upgraded = upgrade_formula(fi, dry_run:, verbose:, skip_formula_names:, dependency_summary:)
        Cleanup.install_formula_clean!(fi.formula) if upgraded && !dry_run && cleanup
        upgraded
      end
      return upgraded_formula_installers unless dry_run

      Install.print_dry_run_dependency_summary(dependency_summary) if dependency_summary
      formulae_to_clean = Cleanup.install_cleanup_formulae(upgraded_formula_installers.map(&:formula))
      if formulae_to_clean.present? &&
         Cleanup.printed_dry_run_output?(Cleanup.dry_run_output(formulae: formulae_to_clean), ohai: true)
        Cleanup.puts_no_install_cleanup_disable_message_if_not_already!
      end
      upgraded_formula_installers
    end

    sig { params(formula: Formula).returns(T::Array[Keg]) }
    def self.outdated_kegs(formula)
      [formula, *formula.old_installed_formulae].map(&:linked_keg)
                                                .select(&:directory?)
                                                .map { |k| Keg.new(Utils::Path.resolved_path(k)) }
    end

    sig { params(formula: Formula, fi_options: Options).void }
    def self.print_upgrade_message(formula, fi_options)
      version_upgrade = if formula.optlinked?
        installed_version = Keg.new(formula.opt_prefix).version
        "#{installed_version} -> #{formula.pkg_version}"
      else
        "-> #{formula.pkg_version}"
      end
      oh1 "Upgrading #{Formatter.identifier(formula.full_specified_name)}"
      puts "  #{version_upgrade} #{fi_options.to_a.join(" ")}"
    end

    sig { void }
    def self.puts_no_installed_dependents_check_disable_message_if_not_already!
      return if Homebrew::EnvConfig.no_env_hints?
      return if Homebrew::EnvConfig.no_installed_dependents_check?
      return if @puts_no_installed_dependents_check_disable_message_if_not_already

      puts "Disable this behaviour by setting `HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK=1`."
      puts "Hide these hints with `HOMEBREW_NO_ENV_HINTS=1` (see `man brew`)."
      @puts_no_installed_dependents_check_disable_message_if_not_already = T.let(true, T.nilable(T::Boolean))
    end
    private_class_method :puts_no_installed_dependents_check_disable_message_if_not_already!
  end
end
