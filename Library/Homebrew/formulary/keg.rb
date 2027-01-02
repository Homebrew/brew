# typed: strict
# frozen_string_literal: true

module Formulary
  # The keg records the source format used for this version, independently of the current tap.
  sig { params(prefix: T.any(Keg, Pathname), name: String).returns(Pathname) }
  def self.keg_formula_path(prefix, name)
    %w[json jsonc].each do |extension|
      json = prefix/".brew/#{name}.#{extension}"
      return json if json.file?
    end

    prefix/".brew/#{name}.rb"
  end

  # Return the {Formula} instance stored in the given keg when it was installed.
  sig { params(keg: Keg).returns(Formula) }
  def self.from_keg(keg)
    with_keg_options(from_path(Formulary.keg_formula_path(keg, keg.name), keg.tab.spec), keg)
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
