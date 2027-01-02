# typed: strict
# frozen_string_literal: true

require "keg"
require "utils/output"

module Homebrew
  module Install
    extend Utils::Output::Mixin

    sig {
      params(formula: Formula, head: T::Boolean, fetch_head: T::Boolean,
             only_dependencies: T::Boolean, force: T::Boolean, quiet: T::Boolean,
             skip_link: T::Boolean, overwrite: T::Boolean, installed_on_request: T::Boolean,
             dry_run: T::Boolean).returns(T::Boolean)
    }
    def self.install_formula?(formula, head: false, fetch_head: false, only_dependencies: false, force: false,
                              quiet: false, skip_link: false, overwrite: false, installed_on_request: true,
                              dry_run: false)
      check_requested_spec(formula, head:)

      installed_head_version = formula.latest_head_version
      version_installed = requested_version_installed?(formula, installed_head_version, head:, fetch_head:)

      installed = formula.any_version_installed?
      check_formula_tap(formula) if installed

      if protect_opt_link?(formula, installed:, force:)
        # keg-only install is only possible when no other version is
        # linked to opt, because installing without any warnings can break
        # dependencies. Therefore before performing other checks we need to be
        # sure the --force switch is passed.
        return true if install_linked_formula?(formula, optlinked: true, only_dependencies:, quiet:)
      elsif version_installed
        # After we're sure the --force switch was passed for linking to opt
        # keg-only we need to be sure that the version we're attempting to
        # install is not already installed.

        installed_version = head ? installed_head_version : formula.pkg_version
        return true if install_existing_version?(formula, installed_version, only_dependencies:, overwrite:, quiet:)
      elsif !installed && (old_formula = formula.old_installed_formulae.first)
        warn_old_formula(old_formula, quiet:)
      elsif formula.migration_needed? && !force
        # Check if the formula we try to install is the same as installed
        # but not migrated one. If --force is passed then install anyway.
        opoo <<~EOS
          #{formula.oldnames_to_migrate.first} is already installed, it's just not migrated.
          To migrate this formula, run:
            brew migrate #{formula}
          Or to force-install it, run:
            brew install #{formula} --force
        EOS
      elsif formula.linked?
        return true if install_linked_formula?(formula, optlinked: false, only_dependencies:, head:, skip_link:)
      else
        # If none of the above is true and the formula is linked, then
        # FormulaInstaller will handle this case.
        return true
      end

      # Even if we don't install this formula, mark it as requested when appropriate.
      mark_installed_on_request(formula, dry_run:) if installed_on_request

      false
    end

    sig {
      params(formula: Formula, installed_head_version: T.nilable(PkgVersion), head: T::Boolean,
             fetch_head: T::Boolean)
        .returns(T::Boolean)
    }
    private_class_method def self.requested_version_installed?(formula, installed_head_version, head:, fetch_head:)
      new_head_installed = installed_head_version &&
                           !formula.head_version_outdated?(installed_head_version, fetch_head:)
      prefix_installed = formula.prefix.exist? && !formula.prefix.empty?
      (head && !!new_head_installed) || prefix_installed
    end

    sig { params(formula: Formula, installed: T::Boolean, force: T::Boolean).returns(T::Boolean) }
    private_class_method def self.protect_opt_link?(formula, installed:, force:)
      formula.keg_only? && installed && formula.optlinked? && !force
    end

    sig { params(formula: Formula, dry_run: T::Boolean).void }
    private_class_method def self.mark_installed_on_request(formula, dry_run:)
      return if dry_run
      return unless formula.opt_prefix.directory?

      keg = Keg.new(Utils::Path.resolved_path(formula.opt_prefix))
      tab = keg.tab
      return if tab.installed_on_request

      tab.installed_on_request = true
      tab.write
    end

    sig { params(formula: Formula, head: T::Boolean).void }
    def self.check_requested_spec(formula, head:)
      # HEAD-only without --HEAD is an error
      if !head && formula.stable.nil?
        odie <<~EOS
          #{formula.full_name} is a HEAD-only formula.
          To install it, run:
            brew install --HEAD #{formula.full_name}
        EOS
      end

      # --HEAD, fail with no head defined
      odie "No head is defined for #{formula.full_name}" if head && formula.head.nil?
    end
    private_class_method :check_requested_spec

    sig { params(old_formula: Formula, quiet: T::Boolean).void }
    def self.warn_old_formula(old_formula, quiet:)
      if !old_formula.linked? && !old_formula.keg_only?
        warn_unlinked(old_formula, old_formula.any_installed_version)
      elsif !quiet
        opoo "#{old_formula.full_name} #{old_formula.any_installed_version} is already installed."
      end
    end
    private_class_method :warn_old_formula

    sig {
      params(formula: Formula, installed_version: T.nilable(PkgVersion), only_dependencies: T::Boolean,
             overwrite: T::Boolean, quiet: T::Boolean).returns(T::Boolean)
    }
    def self.install_existing_version?(formula, installed_version, only_dependencies:, overwrite:, quiet:)
      linked_version = formula.linked_version
      if linked_version && linked_version != installed_version
        opoo <<~EOS unless quiet
          #{formula.full_name} #{installed_version} is already installed.
          The currently linked version is: #{linked_version}
        EOS
        return false
      end
      return true if only_dependencies

      if linked_version
        warn_reinstall(formula, installed_version) unless quiet
      elsif overwrite
        return true
      elsif formula.keg_only? && !formula.keg_only_reason&.versioned_formula?
        opoo <<~EOS
          #{formula.full_name} #{installed_version} is already installed and is keg-only.
          To see how to use it, run:
            brew info #{formula.full_name}
        EOS
      else
        warn_unlinked(formula, installed_version)
      end
      false
    end
    private_class_method :install_existing_version?

    sig {
      params(formula: Formula, optlinked: T::Boolean, only_dependencies: T::Boolean, quiet: T::Boolean,
             head: T::Boolean, skip_link: T::Boolean).returns(T::Boolean)
    }
    def self.install_linked_formula?(formula, optlinked:, only_dependencies:, quiet: false, head: false,
                                     skip_link: false)
      if !formula.outdated? || head
        return true if only_dependencies || skip_link

        if optlinked
          warn_reinstall(formula, formula.pkg_version) unless quiet
        else
          onoe <<~EOS
            #{formula.name} #{formula.linked_version} is already installed
            To install #{formula.pkg_version}, first run:
              brew unlink #{formula.name}
          EOS
        end
        return false
      end

      if !Homebrew::EnvConfig.no_install_upgrade? && !formula.pinned?
        puts "#{formula.name} #{formula.linked_version} is already installed but outdated (so it will be upgraded)."
        return true
      end

      message = if optlinked
        optlinked_version = Keg.for(formula.opt_prefix).version
        "#{formula.full_name} #{optlinked_version} is already installed."
      else
        "#{formula.name} #{formula.linked_version} is already installed"
      end
      target_version = optlinked ? formula.version : formula.pkg_version
      unpin = "brew unpin #{formula.full_name} && " if formula.pinned?
      onoe <<~EOS
        #{message}
        To upgrade to #{target_version}, run:
          #{unpin}brew upgrade #{formula.full_name}
      EOS
      false
    end
    private_class_method :install_linked_formula?

    sig { params(formula: Formula, version: T.nilable(PkgVersion)).void }
    def self.warn_reinstall(formula, version)
      opoo_without_github_actions_annotation <<~EOS
        #{formula.full_name} #{version} is already installed and up-to-date.
        To reinstall #{formula.pkg_version}, run:
          brew reinstall #{formula.name}
      EOS
    end
    private_class_method :warn_reinstall

    sig { params(formula: Formula, version: T.nilable(PkgVersion)).void }
    def self.warn_unlinked(formula, version)
      opoo <<~EOS
        #{formula.full_name} #{version} is already installed but is not linked.
        To link this version, run:
          brew link #{formula.full_name}
      EOS
    end
    private_class_method :warn_unlinked

    sig { params(formulae: T::Array[Formula], build_flags: T::Array[String]).void }
    def self.check_build_flags(formulae, build_flags = ["--build-from-source"])
      return if build_flags.empty?

      unless DevelopmentTools.installed?
        raise BuildFlagsError.new(build_flags, bottled: formulae.all?(&:bottled?))
      end

      warn_on_build_from_source
    end

    sig { void }
    def self.warn_on_build_from_source
      return if Homebrew::EnvConfig.developer?

      opoo "building from source is not supported."
      Diagnostic.support_tiers << 3
    end

    sig { params(all_fatal: T::Boolean).void }
    def self.perform_preinstall_checks_once(all_fatal: false)
      @perform_preinstall_checks_once ||= T.let({}, T.nilable(T::Hash[T::Boolean, TrueClass]))
      @perform_preinstall_checks_once[all_fatal] ||= begin
        perform_preinstall_checks(all_fatal:)
        true
      end
    end

    # Check if the installed formula is from a different tap.
    sig { params(formula: Formula).void }
    def self.check_formula_tap(formula)
      return unless (current_tap_name = formula.tap&.name.presence)

      installed_tap = formula.any_installed_keg&.tab&.tap
      return unless (installed_tap_name = installed_tap&.name.presence)
      return if installed_tap_name == current_tap_name

      odie <<~EOS
        #{formula.name} was installed from the #{Formatter.identifier(installed_tap_name)} tap
        but you are trying to install it from the #{Formatter.identifier(current_tap_name)} tap.
        Formulae with the same name from different taps cannot be installed at the same time.

        To install this version, you must first uninstall the existing formula:
          brew uninstall #{formula.name}
        Then you can install the desired version:
          brew install #{formula.full_name}
      EOS
    end

    sig { params(cc: T.nilable(String)).void }
    def self.check_cc_argv(cc)
      return unless cc

      opoo "You passed `--cc=#{cc}`."
      Diagnostic.support_tiers << 3
    end

    sig { params(all_fatal: T::Boolean).void }
    def self.perform_build_from_source_checks(all_fatal: false)
      Diagnostic.checks(:fatal_build_from_source_checks)
      Diagnostic.checks(:build_from_source_checks, fatal: all_fatal)
    end

    sig { void }
    def self.global_post_install; end

    sig { void }
    def self.check_prefix; end

    sig { params(all_fatal: T::Boolean).void }
    def self.perform_preinstall_checks(all_fatal: false)
      check_prefix
      check_cpu
      attempt_directory_creation
      Diagnostic.checks(:supported_configuration_checks, fatal: all_fatal)
      Diagnostic.checks(:preinstall_checks, fatal: false)
      Diagnostic.checks(:fatal_preinstall_checks)
    end

    sig { void }
    def self.attempt_directory_creation
      Keg.must_exist_directories.each do |dir|
        FileUtils.mkdir_p(dir) unless dir.exist?
      rescue
        nil
      end
    end
    private_class_method :attempt_directory_creation

    sig { void }
    def self.check_cpu
      return unless Hardware::CPU.ppc?

      odie <<~EOS
        Homebrew does not support PowerPC Macs.
        For PowerPC Mac (PPC32/PPC64BE) support, see:
          #{Formatter.url("https://github.com/mistydemeo/tigerbrew")}
      EOS
    end
    private_class_method :check_cpu
  end
end
