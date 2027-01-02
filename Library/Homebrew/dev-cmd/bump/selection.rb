# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class Bump
      sig {
        params(formula_or_cask: T.any(Formula, Cask::Cask)).returns(T::Boolean)
      }
      def skip_ineligible_package!(formula_or_cask)
        disabled = DeprecateDisable.disabled_on_all_platforms?(formula_or_cask)
        if formula_or_cask.is_a?(Formula)
          skip = disabled || formula_or_cask.head_only?
          name = formula_or_cask.name
          formula_status = disabled ? "disabled" : "HEAD-only"
          text = "Formula is #{formula_status} so not accepting updates.\n"
        else
          version = formula_or_cask.version
          skip = disabled || version.nil? || version.latest?
          name = formula_or_cask.token
          text = if disabled
            "Cask is disabled so not accepting updates.\n"
          elsif version.nil?
            "Cask has no version for the current platform so `brew bump` cannot check it.\n"
          else
            "Cask uses `version :latest` so `brew bump` cannot check it.\n"
          end
        end
        if !skip && (tap = formula_or_cask.tap) && !tap.allow_bump?(name)
          skip = true
          text = "#{text.split.first} is autobumped so will have bump PRs opened by BrewTestBot every ~3 hours.\n"
        end
        return false unless skip

        ohai name
        puts text
        true
      end

      private

      sig { returns(T::Array[T.any(Formula, Cask::Cask)]) }
      def packages_to_bump
        if args.auto?
          autobump_packages
        elsif (tap_name = args.tap)
          tap = Tap.fetch(tap_name)
          raise UsageError, "`--tap` requires `--auto` for official taps." if tap.official?

          formula_files = args.cask? ? [] : tap.formula_files
          cask_files = args.formula? ? [] : tap.cask_files
          formula_files.map { |path| Formulary.from_path(path) } +
            cask_files.map { |path| Cask::CaskLoader.from_path(path) }
        elsif args.installed?
          formulae = args.cask? ? [] : Formula.installed
          casks = args.formula? ? [] : Cask::Caskroom.casks
          formulae + casks
        elsif args.named.present?
          T.cast(args.named.to_formulae_and_casks_with_taps, T::Array[T.any(Formula, Cask::Cask)])
        else
          formulae = args.cask? ? [] : Formula.all
          casks = args.formula? ? [] : Cask::Cask.all
          formulae + casks
        end
      end

      sig { returns(T::Array[T.any(Formula, Cask::Cask)]) }
      def autobump_packages
        raise UsageError, "`--formula` or `--cask` must be passed with `--auto`." if !args.formula? && !args.cask?

        tap_arg = args.tap
        raise UsageError, "`--tap=` must be passed with `--auto`." if tap_arg.blank?

        tap = Tap.fetch(tap_arg)
        autobump_list = tap.autobump
        what = args.cask? ? "casks" : "formulae"
        raise UsageError, "No autobumped #{what} found." if autobump_list.blank?

        # Only run bump on the first formula in each synced group
        if args.bump_synced? && args.formula?
          synced_formulae = Set.new(tap.synced_versions_formulae.flat_map { it.drop(1) })
        end

        autobump_list.filter_map do |name|
          qualified_name = "#{tap.name}/#{name}"
          next Cask::CaskLoader.load(qualified_name) if args.cask?
          next if synced_formulae&.include?(name)

          Formulary.factory(qualified_name)
        end
      end

      sig {
        params(
          formula:     Formula,
          new_version: T.nilable(T.any(Version, Cask::DSL::Version)),
        ).returns(T::Array[String])
      }
      def synced_with(formula, new_version)
        synced_with = []

        formula.tap&.synced_versions_formulae&.each do |synced_formulae|
          next unless synced_formulae.include?(formula.name)

          synced_formulae.each do |synced_formula|
            synced_formula = Formulary.factory(synced_formula)
            next if synced_formula == formula.name

            synced_with << synced_formula.name if synced_formula.version != new_version
          end
        end

        synced_with
      end

      sig { params(tap: Tap, casks: T::Boolean).returns(T::Array[T.any(Formula, Cask::Cask)]) }
      def autobumped_formulae_or_casks(tap, casks: false)
        autobump_list = tap.autobump
        autobump_list.map do |name|
          qualified_name = "#{tap.name}/#{name}"
          if casks
            Cask::CaskLoader.load(qualified_name)
          else
            Formulary.factory(qualified_name)
          end
        end
      end
    end
  end
end
