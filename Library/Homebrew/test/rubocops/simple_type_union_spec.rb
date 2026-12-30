# typed: strict
# frozen_string_literal: true

require "rubocops/simple_type_union"

RSpec.describe RuboCop::Cop::Homebrew::SimpleTypeUnion, :config do
  it "merges nested `T.any` unions" do
    expect_offense(<<~RUBY)
      T.let(foo, T.any(String, T.any(Symbol, Integer)))
                 ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ Use one `T.any` for a union, inside `T.nilable` if it can be `nil`.
      T.let(foo, T.nilable(T.any(T.any(String, Symbol), T.any(Integer, Float))))
                 ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ Use one `T.any` for a union, inside `T.nilable` if it can be `nil`.
    RUBY

    expect_correction(<<~RUBY)
      T.let(foo, T.any(String, Symbol, Integer))
      T.let(foo, T.nilable(T.any(String, Symbol, Integer, Float)))
    RUBY
  end

  it "moves a nested `T.nilable` outside the union" do
    expect_offense(<<~RUBY)
      T.let(foo, T.any(T.nilable(String), Symbol))
                 ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ Use one `T.any` for a union, inside `T.nilable` if it can be `nil`.
      T.let(foo, T.any(String, T.nilable(T.any(Symbol, Integer))))
                 ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ Use one `T.any` for a union, inside `T.nilable` if it can be `nil`.
      T.let(foo, ::T.any(String, ::T.nilable(Symbol)))
                 ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ Use one `T.any` for a union, inside `T.nilable` if it can be `nil`.
    RUBY

    expect_correction(<<~RUBY)
      T.let(foo, T.nilable(T.any(String, Symbol)))
      T.let(foo, T.nilable(T.any(String, Symbol, Integer)))
      T.let(foo, ::T.nilable(::T.any(String, Symbol)))
    RUBY
  end

  it "merges nested `T.nilable` types" do
    expect_offense(<<~RUBY)
      T.let(foo, T.nilable(T.nilable(String)))
                 ^^^^^^^^^^^^^^^^^^^^^^^^^^^^ Use one `T.any` for a union, inside `T.nilable` if it can be `nil`.
    RUBY

    expect_correction(<<~RUBY)
      T.let(foo, T.nilable(String))
    RUBY
  end

  it "removes repeated types" do
    expect_offense(<<~RUBY)
      T.let(foo, T.any(String, Symbol, String))
                 ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ Do not repeat types in a union.
      T.let(foo, T.nilable(T.any(T::Array[String], String, T::Array[String])))
                 ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ Do not repeat types in a union.
      T.let(foo, T.any(String, String))
                 ^^^^^^^^^^^^^^^^^^^^^ Do not repeat types in a union.
    RUBY

    expect_correction(<<~RUBY)
      T.let(foo, T.any(String, Symbol))
      T.let(foo, T.nilable(T.any(T::Array[String], String)))
      T.let(foo, String)
    RUBY
  end

  it "removes types repeated by a nested union" do
    expect_offense(<<~RUBY)
      T.let(foo, T.any(String, T.nilable(String)))
                 ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ Use one `T.any` for a union, inside `T.nilable` if it can be `nil`.
    RUBY

    expect_correction(<<~RUBY)
      T.let(foo, T.nilable(String))
    RUBY
  end

  it "corrects a union before the ones inside its generic types" do
    expect_offense(<<~RUBY)
      T.let(foo, T.any(String, T.any(Symbol, T::Array[T.any(String, T.nilable(Symbol))])))
                                                      ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ Use one `T.any` for a union, inside `T.nilable` if it can be `nil`.
                 ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ Use one `T.any` for a union, inside `T.nilable` if it can be `nil`.
    RUBY

    expect_correction(<<~RUBY, loop: false)
      T.let(foo, T.any(String, Symbol, T::Array[T.any(String, T.nilable(Symbol))]))
    RUBY
  end

  it "does not remove comments" do
    expect_offense(<<~RUBY)
      T.any(
      ^^^^^^ Use one `T.any` for a union, inside `T.nilable` if it can be `nil`.
        # A name
        String,
        T.any(Symbol, Integer),
      )
    RUBY

    expect_no_corrections
  end

  it "allows a nilable union" do
    expect_no_offenses(<<~RUBY)
      T.let(foo, T.nilable(T.any(String, Symbol)))
    RUBY
  end

  it "allows unions inside other generic types" do
    expect_no_offenses(<<~RUBY)
      T.let(foo, T.any(String, T::Array[T.any(String, Symbol)], T::Hash[String, T.nilable(String)]))
      T.let(foo, T.nilable(T::Array[T.nilable(String)]))
    RUBY
  end
end
