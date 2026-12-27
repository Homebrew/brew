# typed: strict
# frozen_string_literal: true

module Homebrew
  module Livecheck
    module Packages
      # Uses `formulae_and_casks_to_check` to identify taps in use other than
      # homebrew/core and homebrew/cask and loads strategies from them.
      sig { params(formulae_and_casks_to_check: T::Array[T.any(Formula, Cask::Cask)]).void }
      def load_other_tap_strategies(formulae_and_casks_to_check)
        other_taps = {}
        formulae_and_casks_to_check.each do |formula_or_cask|
          tap = formula_or_cask.tap
          next unless tap
          next if tap.core_tap?
          next if tap.core_cask_tap?
          next if other_taps[tap.name]

          other_taps[tap.name] = tap
        end
        other_taps = other_taps.sort.to_h

        other_taps.each_value do |tap|
          tap_strategy_path = "#{tap.path}/livecheck/strategy"
          Dir["#{tap_strategy_path}/*.rb"].each { require(it) } if Dir.exist?(tap_strategy_path)
        end
      end

      # Resolve formula/cask references in `livecheck` blocks to a final formula
      # or cask.
      sig {
        params(
          formula_or_cask:       T.any(Formula, Cask::Cask),
          first_formula_or_cask: T.any(Formula, Cask::Cask),
          references:            T::Array[T.any(Formula, Cask::Cask)],
          full_name:             T::Boolean,
          debug:                 T::Boolean,
        ).returns(T.nilable(T::Array[T.untyped]))
      }
      def resolve_livecheck_reference(
        formula_or_cask,
        first_formula_or_cask = formula_or_cask,
        references = [],
        full_name: false,
        debug: false
      )
        # Check the `livecheck` block for a formula or cask reference
        livecheck = formula_or_cask.livecheck
        livecheck_formula = livecheck.formula
        livecheck_cask = livecheck.cask
        return [nil, references] if livecheck_formula.blank? && livecheck_cask.blank?

        # Keep both metadata and source download progress out of JSON output.
        referenced_formula_or_cask = Formulary.with_context(quiet: true, verbose: false) do
          loader = Homebrew::API.with_api_env(
            allow_api: !(livecheck_formula ? CoreTap.instance : CoreCaskTap.instance).installed?,
          ) do
            if livecheck_formula
              Formulary.loader_for(livecheck_formula.to_s, warn: false)
            else
              Cask::CaskLoader.loader_for(livecheck_cask)
            end
          end

          # API metadata omits livecheck blocks.
          case loader
          when Formulary::FromAPILoader
            Homebrew::API::Formula.source_download_formula(loader.get_formula(:stable))
          when Cask::CaskLoader::FromAPILoader
            Homebrew::API::Cask.source_download_cask(loader.token)
          else
            # Check local tap trust against the checkout's actual remote.
            Homebrew::API.with_no_api_env do
              loader.is_a?(Formulary::FormulaLoader) ? loader.get_formula(:stable) : loader.load(config: nil)
            end
          end
        end

        # Error if a `livecheck` block references a formula/cask that was already
        # referenced (or itself)
        if referenced_formula_or_cask == first_formula_or_cask ||
           referenced_formula_or_cask == formula_or_cask ||
           references.include?(referenced_formula_or_cask)
          if debug
            # Print the chain of references for debugging
            puts "Reference Chain:"
            puts package_or_resource_name(first_formula_or_cask, full_name:)

            references << referenced_formula_or_cask
            references.each do |ref_formula_or_cask|
              puts package_or_resource_name(ref_formula_or_cask, full_name:)
            end
          end

          raise "Circular formula/cask reference encountered"
        end
        references << referenced_formula_or_cask

        # Check the referenced formula/cask for a reference
        next_referenced_formula_or_cask, next_references = resolve_livecheck_reference(
          referenced_formula_or_cask,
          first_formula_or_cask,
          references,
          full_name:,
          debug:,
        )

        # Returning references along with the final referenced formula/cask
        # allows us to print the chain of references in the debug output
        [
          next_referenced_formula_or_cask || referenced_formula_or_cask,
          next_references,
        ]
      end
    end
  end
end
