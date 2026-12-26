# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class UpgradeCmd
      sig { params(formulae: T::Array[Formula], include_sizes: T::Boolean).returns(T::Array[VersionChange]) }
      def formula_version_changes(formulae, include_sizes: false)
        formulae.map do |formula|
          if include_sizes && args.build_from_source_formulae.exclude?(formula.name)
            size = Install.bottle_download_size(formula, debug: args.debug?)
          end
          if formula.optlinked?
            old_version = Keg.new(formula.opt_prefix).version
            new_version = formula_upgrade_display_version(formula, old_version)
            VersionChange.new(name: formula.full_specified_name, old_version: old_version.to_s, new_version:, size:)
          else
            VersionChange.new(name: formula.full_specified_name, new_version: formula.pkg_version.to_s, size:)
          end
        end
      end

      sig {
        params(ask: T::Boolean)
          .returns([T::Array[Formula], T::Array[Cask::Cask],
                    T::Array[T.any(FormulaOrCaskUnavailableError, NoSuchKegError)]])
      }
      def upgrade_targets(ask:)
        if args.build_from_source? && args.named.empty?
          raise ArgumentError, "`--build-from-source` requires at least one formula"
        end
        raise UsageError, "`--minimum-version` requires exactly one formula or cask argument." if
          minimum_version.present? && args.named.length != 1

        if (named = args.named.presence)
          unless args.dry_run?
            Homebrew::Trust.trust_fully_qualified_items!(named, type: args.only_formula_or_cask,
                                                                ask:)
          end

          formulae, casks, unavailable_errors = named.to_resolved_packages
        else
          formulae = T.let([], T::Array[Formula])
          casks = T.let([], T::Array[Cask::Cask])
          unavailable_errors = T.let([], T::Array[T.any(FormulaOrCaskUnavailableError, NoSuchKegError)])
        end

        if args.vulnerable?
          require "vulns"
          raise UsageError, "`--vulnerable` only supports formulae." if casks.present?
          raise unavailable_errors.fetch(0) if unavailable_errors.present?

          formulae = Homebrew::Vulns.select_vulnerable(
            (formulae.presence || Formula.installed).select { |formula| formula_outdated?(formula) },
            severity: args.severity,
          )
        end

        [formulae, casks, unavailable_errors]
      end

      private

      sig { params(formula: Formula).returns(T::Boolean) }
      def fetched_head_formula_current?(formula)
        return false unless args.fetch_HEAD?
        return false unless formula.head?
        return false unless formula.optlinked?

        old_version = Keg.new(formula.opt_prefix).version
        return false unless old_version.head?

        formula.latest_head_pkg_version(fetch_head: true).to_s == old_version.to_s
      end

      sig { params(casks: T::Array[Cask::Cask], quiet: T::Boolean).returns(T::Array[Cask::Cask]) }
      def minimum_version_casks(casks, quiet: args.quiet?)
        version = minimum_version
        return casks if version.blank?

        casks.select do |cask|
          if MinimumVersion.cask_installed_below?(cask, version)
            true
          else
            unless quiet
              opoo "Not upgrading #{cask.token}, the installed version is not below the minimum version #{version}"
            end
            false
          end
        end
      end

      sig { params(formula: Formula, old_version: PkgVersion).returns(String) }
      def formula_upgrade_display_version(formula, old_version)
        return formula.pkg_version.to_s if !old_version.head? || !formula.head?
        return formula.pkg_version.to_s if formula.pkg_version.to_s != old_version.to_s
        return "latest HEAD" unless args.fetch_HEAD?

        latest_head_version = formula.latest_head_pkg_version(fetch_head: true)
        return "latest HEAD" if latest_head_version.to_s == old_version.to_s

        latest_head_version.to_s
      end
    end
  end
end
