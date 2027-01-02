# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class UpgradeCmd
      sig {
        params(formulae: T::Array[Formula], show_upgrade_summary: T::Boolean,
               dry_run: T::Boolean).returns(T.nilable(FormulaeUpgradeContext))
      }
      def formulae_upgrade_context(formulae, show_upgrade_summary: true, dry_run: args.dry_run?)
        Install.check_build_flags(formulae) if args.build_from_source?

        quiet = args.quiet? || (dry_run && !args.dry_run?)
        outdated = outdated_formulae(formulae, quiet:)

        return if outdated.blank?

        pinned, outdated = outdated.partition(&:pinned?)
        formulae_to_install = outdated.map do |f|
          f_latest = f.latest_formula
          f_latest.latest_version_installed? ? f : f_latest
        end

        show_formulae_to_install(formulae_to_install, dry_run:, show_upgrade_summary:)

        Install.perform_preinstall_checks_once

        formulae_installer = Upgrade.formula_installers(
          formulae_to_install,
          dry_run:,
          overwrite: args.overwrite?,
          **upgrade_options,
        )

        if formulae_installer.empty? && formulae_to_install.present?
          final_upgrade_summary.pinned_formulae_if_upgrading.concat(unchanged_versions(pinned))
          return
        end

        if pinned.any? && formulae.any? && dry_run == args.dry_run?
          ofail "Not upgrading #{pinned.count} pinned #{Utils.pluralize("package", pinned.count)}:"
        end

        dependants = if formulae_installer.blank?
          Homebrew::Upgrade::Dependents.new(upgradeable: [], pinned: [], skipped: [])
        else
          Upgrade.dependants(formulae_to_install, dry_run:, ask: !args.no_ask?, **upgrade_options)
        end

        FormulaeUpgradeContext.new(
          formulae_to_install:,
          formulae_installer:  formulae_installer,
          dependants:,
          pinned_formulae:     pinned,
        )
      end

      private

      sig {
        params(formulae_to_install: T::Array[Formula], dry_run: T::Boolean, show_upgrade_summary: T::Boolean)
          .void
      }
      def show_formulae_to_install(formulae_to_install, dry_run:, show_upgrade_summary:)
        return if formulae_to_install.empty? || !show_upgrade_summary

        verb = dry_run ? "Would upgrade" : "Upgrading"
        count = formulae_to_install.count
        oh1 "#{verb} #{count} outdated #{Utils.pluralize("package", count)}:"
        puts Formatter.version_changes(formula_version_changes(formulae_to_install)).join("\n") if
          args.no_ask?
      end

      sig { params(formulae: T::Array[Formula], quiet: T::Boolean).returns(T::Array[Formula]) }
      def outdated_formulae(formulae, quiet:)
        return Formula.installed.select { |f| formula_outdated?(f) } if formulae.blank?

        if minimum_version.present?
          outdated, not_outdated = formulae.partition do |f|
            f.outdated?(fetch_head: args.fetch_HEAD?)
          end
          outdated, minimum_version_skipped = outdated.partition do |f|
            MinimumVersion.formula_outdated_kegs(f, minimum_version, fetch_head: args.fetch_HEAD?).present?
          end

          minimum_version_skipped.each do |f|
            next if quiet

            opoo "Not upgrading #{f.full_specified_name}, the installed version is not below " \
                 "the minimum version #{minimum_version}"
          end
        else
          outdated, not_outdated = formulae.partition do |f|
            formula_outdated?(f)
          end
        end

        not_outdated.each do |f|
          latest_keg = f.installed_kegs.max_by(&:scheme_and_version)
          if latest_keg.nil?
            ofail "#{f.full_specified_name} not installed"
          else
            opoo "#{f.full_specified_name} #{latest_keg.version} already installed" unless quiet
          end
        end
        outdated
      end

      sig { returns(T.nilable(String)) }
      def minimum_version = args.minimum_version || args.min_version

      sig { params(formula: Formula).returns(T::Boolean) }
      def formula_outdated?(formula)
        outdated = formula.outdated?(fetch_head: args.fetch_HEAD?)
        return false if outdated && fetched_head_formula_current?(formula)

        version = minimum_version
        return outdated if version.blank?

        outdated && MinimumVersion.formula_outdated_kegs(formula, version, fetch_head: args.fetch_HEAD?).present?
      end

      sig {
        returns({
          flags: T::Array[String], force_bottle: T::Boolean, build_from_source_formulae: T::Array[String],
          interactive: T::Boolean, keep_tmp: T::Boolean, debug_symbols: T::Boolean,
          force: T::Boolean, debug: T::Boolean, quiet: T::Boolean, verbose: T::Boolean
        })
      }
      def upgrade_options
        {
          flags:                      args.flags_only,
          force_bottle:               args.force_bottle?,
          build_from_source_formulae: args.build_from_source_formulae,
          interactive:                args.interactive?,
          keep_tmp:                   args.keep_tmp?,
          debug_symbols:              args.debug_symbols?,
          force:                      args.force?,
          debug:                      args.debug?,
          quiet:                      args.quiet?,
          verbose:                    args.verbose?,
        }
      end
    end
  end
end
