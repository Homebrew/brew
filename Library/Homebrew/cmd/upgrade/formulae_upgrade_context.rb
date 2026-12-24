# typed: strict
# frozen_string_literal: true

require "upgrade"

module Homebrew
  module Cmd
    class UpgradeCmd
      class FormulaeUpgradeContext < T::Struct
        const :formulae_to_install, T::Array[Formula]
        const :formulae_installer, T::Array[FormulaInstaller]
        const :dependants, Homebrew::Upgrade::Dependents
        const :pinned_formulae, T::Array[Formula], default: []
        const :dependent_formulae_installer, T::Array[FormulaInstaller], default: []
      end
    end
  end
end
