# typed: strict
# frozen_string_literal: true

module Cask
  class Installer
    sig { void }
    def satisfy_cask_and_formula_dependencies
      # Check before returning for dependency casks, as only they check the
      # formulae that their own containers need.
      forbidden_tap_check
      forbidden_cask_and_formula_check

      return unless @top_level

      formulae_and_casks = cask_and_formula_dependencies

      return if formulae_and_casks.empty?

      missing_formulae_and_casks = missing_cask_and_formula_dependencies

      if missing_formulae_and_casks.empty?
        puts "All dependencies satisfied."
        return
      end

      ohai "Installing dependencies: #{missing_formulae_and_casks.join(", ")}"
      if skip_cask_deps?
        missing_formulae_and_casks.grep(Cask).each do |dependency|
          opoo "`--skip-cask-deps` is set; skipping installation of #{dependency}."
        end
      end

      cask_installers, formula_installers = dependency_installers
      if (failed_installer = cask_installers.find(&:download_failed?))
        raise CaskError, "Dependency download failed for #{failed_installer.cask}."
      end

      cask_installers = cask_installers.select { |installer| missing_formulae_and_casks.include?(installer.cask) }
      formula_installers = formula_installers.select do |installer|
        missing_formulae_and_casks.include?(installer.formula)
      end
      if @dependencies_enqueued
        formula_installers = Homebrew::Install.reject_failed_downloads(formula_installers,
                                                                       download_queue: @download_queue)
        ::Utils::Analytics.report_installs(formulae: formula_installers, casks: cask_installers)
      else
        cask_installers.each(&:download_with_checks)
        ::Utils::Analytics.report_installs(casks: cask_installers)
      end
      cask_installers.each do |installer|
        installer.check_conflicts
        installer.install
      end

      return if formula_installers.empty?

      install_formula_dependencies(formula_installers)
    end

    sig {
      params(defer_fetch: T::Boolean)
        .returns([T::Array[Installer], T::Array[FormulaInstaller]])
    }
    def dependency_installers(defer_fetch: false)
      if @dependency_cask_installers && @dependency_formula_installers
        return [@dependency_cask_installers, @dependency_formula_installers]
      end

      cask_installers = T.let([], T::Array[Installer])
      formula_installers = T.let([], T::Array[FormulaInstaller])
      missing_cask_and_formula_dependencies.each do |cask_or_formula|
        if cask_or_formula.is_a?(Cask)
          next if skip_cask_deps?

          cask_installers << Installer.new(
            cask_or_formula,
            adopt:                adopt?,
            binaries:             binaries?,
            force:                false,
            installed_on_request: false,
            top_level:            false,
            quiet:                quiet?,
            require_sha:          require_sha?,
            verbose:              verbose?,
            download_queue:       @download_queue,
            defer_fetch:,
          )
        else
          formula_installers << FormulaInstaller.new(
            cask_or_formula,
            **{
              show_header:          true,
              installed_on_request: false,
              verbose:              verbose?,
            }.compact,
          )
        end
      end

      @dependency_cask_installers = cask_installers
      @dependency_formula_installers = formula_installers
      [cask_installers, formula_installers]
    end

    sig { void }
    def record_caveats
      self.class.record_caveats(@cask)
    end

    private

    sig { params(formula_installers: T::Array[FormulaInstaller]).void }
    def install_formula_dependencies(formula_installers)
      Homebrew::Install.perform_preinstall_checks_once
      formula_installers = Homebrew::Install.fetch_formulae(formula_installers) unless @dependencies_enqueued
      formula_installers.each do |formula_installer|
        next if formula_installer.formula.any_version_installed? && formula_installer.formula.optlinked?

        formula_installer.install
        formula_installer.finish
      end
    end
  end
end
