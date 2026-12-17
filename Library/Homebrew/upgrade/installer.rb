# typed: strict
# frozen_string_literal: true

module Homebrew
  module Upgrade
    sig {
      params(formula_installer: FormulaInstaller, dry_run: T::Boolean, verbose: T::Boolean,
             skip_formula_names: T::Array[String],
             dependency_summary: T.nilable(Install::DependencySummary)).returns(T::Boolean)
    }
    def self.upgrade_formula(formula_installer, dry_run: false, verbose: false, skip_formula_names: [],
                             dependency_summary: nil)
      formula = formula_installer.formula

      if dry_run
        Install.print_dry_run_dependencies(formula, formula_installer.compute_dependencies,
                                           skip_formula_names:, dependency_summary:) do |f|
          formula_version_change(f)
        end
        return true
      end

      Install.install_formula(formula_installer, upgrade: true)
      true
    rescue BuildError => e
      e.dump(verbose:)
      puts
      Homebrew.failed = true
      false
    rescue => e
      # Keep a single failed upgrade (e.g. a bottle that fails to extract)
      # from aborting the rest of the batch while still failing the run.
      ofail "#{formula_installer.formula.full_specified_name}: #{e}"
      false
    end

    sig {
      params(formula: Formula, flags: T::Array[String], download_queue: Homebrew::DownloadQueue,
             force_bottle: T::Boolean,
             build_from_source_formulae: T::Array[String], interactive: T::Boolean,
             keep_tmp: T::Boolean, debug_symbols: T::Boolean, force: T::Boolean,
             overwrite: T::Boolean, debug: T::Boolean, quiet: T::Boolean,
             verbose: T::Boolean).returns(FormulaInstaller)
    }
    def self.create_formula_installer(
      formula,
      flags:,
      download_queue:,
      force_bottle: false,
      build_from_source_formulae: [],
      interactive: false,
      keep_tmp: false,
      debug_symbols: false,
      force: false,
      overwrite: false,
      debug: false,
      quiet: false,
      verbose: false
    )
      keg = if formula.optlinked?
        Keg.new(Utils::Path.resolved_path(formula.opt_prefix))
      else
        formula.installed_kegs.find(&:optlinked?)
      end

      if keg
        tab = keg.tab
        link_keg = keg.linked?
        installed_on_request = tab.installed_on_request == true
        build_bottle = tab.built_bottle?
      else
        link_keg = nil
        installed_on_request = true
        build_bottle = false
      end

      build_options = BuildOptions.new(Options.create(flags), formula.options)
      options = build_options.used_options
      options |= formula.build.used_options
      options &= formula.options

      FormulaInstaller.new(
        formula,
        **{
          download_queue:,
          options:,
          link_keg:,
          installed_on_request:,
          build_bottle:,
          force_bottle:,
          build_from_source_formulae:,
          interactive:,
          keep_tmp:,
          debug_symbols:,
          force:,
          overwrite:,
          debug:,
          quiet:,
          verbose:,
        }.compact,
      )
    end
    private_class_method :create_formula_installer
  end
end
