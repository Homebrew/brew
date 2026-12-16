# typed: strict
# frozen_string_literal: true

module Formulary
  # Return the {Formula} instance stored in the given keg when it was installed.
  # Falls back to the current formula if it is missing or uses DSL that has since been removed.
  sig { params(keg: Keg).returns(Formula) }
  def self.from_keg(keg)
    path = keg/".brew/#{keg.name}.rb"
    return current_from_keg(keg) unless path.file?

    with_keg_options(from_path(path, keg.tab.spec), keg)
  rescue FormulaUnreadableError, FormulaClassUnavailableError
    current_from_keg(keg)
  end

  sig { params(formula: Formula, keg: Keg).returns(Formula) }
  private_class_method def self.with_keg_options(formula, keg)
    tab = keg.tab
    formula.build = tab
    tab.used_options = Tab.remap_deprecated_options(formula.deprecated_options, tab.used_options).as_flags
    formula.version.update_commit(keg.version.version.commit) if formula.head? && keg.version.head?
    formula
  end
end
