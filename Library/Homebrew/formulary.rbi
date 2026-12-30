# typed: strict

module Formulary
  sig {
    params(
      ref:           String,
      spec:          Symbol,
      alias_path:    T.nilable(T.any(Pathname, String)),
      warn:          T::Boolean,
      force_bottle:  T::Boolean,
      flags:         T::Array[String],
      ignore_errors: T::Boolean,
    ).returns(Formula)
  }
  def self.factory(ref, spec = :stable, alias_path: nil, warn: false, force_bottle: false, flags: [],
                   ignore_errors: false)
  end

  sig { params(ref: String, warn: T::Boolean).returns(FormulaLoader) }
  def self.loader_for(ref, warn: true); end
end
