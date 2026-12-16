# typed: strict
# frozen_string_literal: true

module Homebrew
  module Install
    sig {
      params(formulae_to_install: T::Array[Formula], installed_on_request: T::Boolean,
             build_bottle: T::Boolean, force_bottle: T::Boolean,
             bottle_arch: T.nilable(String), ignore_deps: T::Boolean, only_deps: T::Boolean,
             include_test_formulae: T::Array[String], build_from_source_formulae: T::Array[String],
             cc: T.nilable(String), git: T::Boolean, interactive: T::Boolean, keep_tmp: T::Boolean,
             debug_symbols: T::Boolean, force: T::Boolean, overwrite: T::Boolean, debug: T::Boolean,
             quiet: T::Boolean, verbose: T::Boolean, dry_run: T::Boolean, skip_post_install: T::Boolean,
             skip_link: T::Boolean).returns(T::Array[FormulaInstaller])
    }
    def self.formula_installers(
      formulae_to_install,
      installed_on_request: true,
      build_bottle: false,
      force_bottle: false,
      bottle_arch: nil,
      ignore_deps: false,
      only_deps: false,
      include_test_formulae: [],
      build_from_source_formulae: [],
      cc: nil,
      git: false,
      interactive: false,
      keep_tmp: false,
      debug_symbols: false,
      force: false,
      overwrite: false,
      debug: false,
      quiet: false,
      verbose: false,
      dry_run: false,
      skip_post_install: false,
      skip_link: false
    )
      formulae_to_install.filter_map do |formula|
        Migrator.migrate_if_needed(formula, force:, dry_run:)
        build_options = formula.build

        FormulaInstaller.new(
          formula,
          options:                    build_options.used_options,
          installed_on_request:       installed_on_request || Tab.for_formula(formula).installed_on_request,
          build_bottle:,
          force_bottle:,
          bottle_arch:,
          ignore_deps:,
          only_deps:,
          include_test_formulae:,
          build_from_source_formulae:,
          cc:,
          git:,
          interactive:,
          keep_tmp:,
          debug_symbols:,
          force:,
          overwrite:,
          debug:,
          quiet:,
          verbose:,
          skip_post_install:,
          skip_link:,
        )
      end
    end

    sig {
      params(
        formulae:      T::Array[Formula],
        casks:         T::Array[Cask::Cask],
        dry_run:       T::Boolean,
        display_times: T::Boolean,
      ).void
    }
    def self.finish_installation(formulae:, casks:, dry_run: false, display_times: false)
      Cleanup.install_clean!(formulae:, casks:) unless dry_run
      Cleanup.periodic_clean!(dry_run:)
      Homebrew.messages.display_messages(force_caveats: true, display_times:)
    end

    sig { params(formula_installer: FormulaInstaller, upgrade: T::Boolean).void }
    def self.install_formula(formula_installer, upgrade:)
      formula = formula_installer.formula

      formula_installer.check_installation_already_attempted

      if upgrade
        Upgrade.print_upgrade_message(formula, formula_installer.options)

        kegs = Upgrade.outdated_kegs(formula)
        linked_kegs = kegs.select(&:linked?)
      else
        formula.print_tap_action
      end

      # first we unlink the currently active keg for this formula otherwise it is
      # possible for the existing build to interfere with the build we are about to
      # do! Seriously, it happens!
      kegs.each(&:unlink) if kegs.present?

      formula_installer.install
      formula_installer.finish
    rescue FormulaInstallationAlreadyAttemptedError
      # We already attempted to upgrade f as part of the dependency tree of
      # another formula. In that case, don't generate an error, just move on.
      nil
    ensure
      # restore previous installation state if build failed
      begin
        linked_kegs&.each(&:link) unless formula&.latest_version_installed?
      rescue
        nil
      end
    end

    sig { params(formula: Formula).returns(T::Array[Keg]) }
    def self.outdated_kegs(formula)
      [formula, *formula.old_installed_formulae].map(&:linked_keg)
                                                .select(&:directory?)
                                                .map { |k| Keg.new(Utils::Path.resolved_path(k)) }
    end
    private_class_method :outdated_kegs
  end
end
