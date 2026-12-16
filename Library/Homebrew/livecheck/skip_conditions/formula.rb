# typed: strict
# frozen_string_literal: true

module Homebrew
  module Livecheck
    module SkipConditions
      sig {
        params(
          formula:            Formula,
          _livecheck_defined: T::Boolean,
          full_name:          T::Boolean,
          verbose:            T::Boolean,
        ).returns(T::Hash[Symbol, T.untyped])
      }
      private_class_method def self.formula_head_only(formula, _livecheck_defined, full_name: false, verbose: false)
        return {} if !formula.head_only? || formula.any_version_installed?

        Livecheck.status_hash(
          formula,
          "error",
          ["HEAD only formula must be installed to be checkable"],
          full_name:,
          verbose:,
        )
      end

      sig {
        params(
          formula:           Formula,
          livecheck_defined: T::Boolean,
          full_name:         T::Boolean,
          verbose:           T::Boolean,
        ).returns(T::Hash[Symbol, T.untyped])
      }
      private_class_method def self.formula_deprecated(formula, livecheck_defined, full_name: false, verbose: false)
        return {} if !formula.deprecated? || livecheck_defined

        Livecheck.status_hash(formula, "deprecated", full_name:, verbose:)
      end

      sig {
        params(
          formula:           Formula,
          livecheck_defined: T::Boolean,
          full_name:         T::Boolean,
          verbose:           T::Boolean,
        ).returns(T::Hash[Symbol, T.untyped])
      }
      private_class_method def self.formula_disabled(formula, livecheck_defined, full_name: false, verbose: false)
        return {} if livecheck_defined || !DeprecateDisable.disabled_on_all_platforms?(formula)

        Livecheck.status_hash(formula, "disabled", full_name:, verbose:)
      end

      sig {
        params(
          formula:           Formula,
          livecheck_defined: T::Boolean,
          full_name:         T::Boolean,
          verbose:           T::Boolean,
        ).returns(T::Hash[Symbol, T.untyped])
      }
      private_class_method def self.formula_versioned(formula, livecheck_defined, full_name: false, verbose: false)
        return {} if !formula.versioned_formula? || livecheck_defined

        Livecheck.status_hash(formula, "versioned", full_name:, verbose:)
      end
    end
  end
end
