# typed: strict
# frozen_string_literal: true

require "rubocops/no_union_hash_keys"

RSpec.describe RuboCop::Cop::Homebrew::NoUnionHashKeys, :config do
  it "registers an offense for a union key type" do
    expect_offense(<<~RUBY)
      sig { params(cookies: T::Hash[T.any(String, Symbol), String]).void }
                                    ^^^^^^^^^^^^^^^^^^^^^ Use one type for hash keys. A `String` never equals a `Symbol` or `Pathname` with the same text.
      def fetch(cookies); end
    RUBY
  end

  it "registers an offense for a nilable union key type" do
    expect_offense(<<~RUBY)
      License = T.type_alias { T::Hash[T.nilable(T.any(Symbol, String)), T.untyped] }
                                       ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ Use one type for hash keys. A `String` never equals a `Symbol` or `Pathname` with the same text.
    RUBY
  end

  it "registers an offense for a nested hash type" do
    expect_offense(<<~RUBY)
      T.cast(steps, T::Array[::T::Hash[::T.any(String, Pathname), String]])
                                       ^^^^^^^^^^^^^^^^^^^^^^^^^ Use one type for hash keys. A `String` never equals a `Symbol` or `Pathname` with the same text.
    RUBY
  end

  it "registers an offense for a union with further key types" do
    expect_offense(<<~RUBY)
      T.let({}, T::Hash[T.any(Symbol, Integer, String), String])
                        ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ Use one type for hash keys. A `String` never equals a `Symbol` or `Pathname` with the same text.
    RUBY
  end

  it "registers an offense for a union with nested unions" do
    expect_offense(<<~RUBY)
      T.let({}, T::Hash[T.any(String, T.nilable(Symbol)), Integer])
                        ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ Use one type for hash keys. A `String` never equals a `Symbol` or `Pathname` with the same text.
      T.let({}, T::Hash[T.any(String, T.any(Pathname, Integer)), Integer])
                        ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ Use one type for hash keys. A `String` never equals a `Symbol` or `Pathname` with the same text.
    RUBY
  end

  it "does not register an offense for a union of types that cannot be confused" do
    expect_no_offenses(<<~RUBY)
      T.let({}, T::Hash[T.any(Integer, String), String])
      T.let({}, T::Hash[T.any(Formula, CaskDependent), String])
      T.let({}, T::Hash[T.any(String, T::Array[Symbol]), String])
    RUBY
  end

  it "does not register an offense for a single key type" do
    expect_no_offenses(<<~RUBY)
      T.let({}, T::Hash[Symbol, String])
      T.let({}, T::Hash[T.nilable(Symbol), String])
    RUBY
  end

  it "does not register an offense for a union outside a hash key" do
    expect_no_offenses(<<~RUBY)
      T.let({}, T::Hash[Symbol, T.any(String, Symbol)])
      T.let([], T::Array[T.any(String, Symbol)])
      T.let({}, T::Hash[[T.any(String, Symbol), Integer], String])
    RUBY
  end
end
