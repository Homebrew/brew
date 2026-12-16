# typed: strict
# frozen_string_literal: true

module Homebrew
  module Livecheck
    module SkipConditions
      sig {
        params(
          cask:              Cask::Cask,
          livecheck_defined: T::Boolean,
          full_name:         T::Boolean,
          verbose:           T::Boolean,
        ).returns(T::Hash[Symbol, T.untyped])
      }
      private_class_method def self.cask_deprecated(cask, livecheck_defined, full_name: false, verbose: false)
        return {} if !cask.deprecated? || livecheck_defined
        return {} if cask.disable_date && cask.deprecation_reason == :fails_gatekeeper_check

        Livecheck.status_hash(cask, "deprecated", full_name:, verbose:)
      end

      sig {
        params(
          cask:              Cask::Cask,
          livecheck_defined: T::Boolean,
          full_name:         T::Boolean,
          verbose:           T::Boolean,
        ).returns(T::Hash[Symbol, T.untyped])
      }
      private_class_method def self.cask_disabled(cask, livecheck_defined, full_name: false, verbose: false)
        return {} if livecheck_defined || !DeprecateDisable.disabled_on_all_platforms?(cask)

        Livecheck.status_hash(cask, "disabled", full_name:, verbose:)
      end

      sig {
        params(
          cask:               Cask::Cask,
          _livecheck_defined: T::Boolean,
          full_name:          T::Boolean,
          verbose:            T::Boolean,
          extract_plist:      T::Boolean,
        ).returns(T::Hash[Symbol, T.untyped])
      }
      private_class_method def self.cask_extract_plist(
        cask,
        _livecheck_defined,
        full_name: false,
        verbose: false,
        extract_plist: false
      )
        return {} if extract_plist || cask.livecheck.strategy != :extract_plist

        Livecheck.status_hash(
          cask,
          "skipped",
          ["Use `--extract-plist` to enable checking multiple casks with ExtractPlist strategy"],
          full_name:,
          verbose:,
        )
      end

      sig {
        params(
          cask:              Cask::Cask,
          livecheck_defined: T::Boolean,
          full_name:         T::Boolean,
          verbose:           T::Boolean,
        ).returns(T::Hash[Symbol, T.untyped])
      }
      private_class_method def self.cask_version_latest(cask, livecheck_defined, full_name: false, verbose: false)
        return {} if !(cask.present? && cask.version&.latest?) || livecheck_defined

        Livecheck.status_hash(cask, "latest", full_name:, verbose:)
      end

      sig {
        params(
          cask:              Cask::Cask,
          livecheck_defined: T::Boolean,
          full_name:         T::Boolean,
          verbose:           T::Boolean,
        ).returns(T::Hash[Symbol, T.untyped])
      }
      private_class_method def self.cask_url_unversioned(cask, livecheck_defined, full_name: false, verbose: false)
        return {} if !(cask.present? && cask.url&.unversioned?) || livecheck_defined

        Livecheck.status_hash(cask, "unversioned", full_name:, verbose:)
      end
    end
  end
end
