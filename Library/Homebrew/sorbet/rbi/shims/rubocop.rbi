# typed: strict

module RuboCop::RSpec::ExpectOffense
  sig { params(correction: String, loop: T::Boolean, source: T.nilable(String)).void }
  def expect_correction(correction, loop: true, source: nil); end

  sig { params(source: String, file: T.nilable(T.any(String, Pathname, File))).void }
  def expect_no_offenses(source, file = nil); end

  sig {
    params(
      source:       String,
      file:         T.nilable(T.any(String, Pathname, File)),
      severity:     T.nilable(Symbol),
      chomp:        T::Boolean,
      replacements: T.anything,
    ).void
  }
  def expect_offense(source, file = nil, severity: nil, chomp: false, **replacements); end
end
