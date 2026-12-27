# typed: strict
# frozen_string_literal: true

require "rubocops/one_letter_block_parameter"

RSpec.describe RuboCop::Cop::Homebrew::OneLetterBlockParameter, :config do
  it "corrects a one-letter parameter" do
    expect_offense(<<~RUBY)
      artifacts.map { |a| { path: a.target } }
                                  ^ Use `it` block parameter.
    RUBY

    expect_correction(<<~RUBY)
      artifacts.map {  { path: it.target } }
    RUBY
  end

  it "ignores multi-line blocks" do
    expect_no_offenses(<<~RUBY)
      formulae.each do |f|
        puts f.name
        install(f)
      end
    RUBY
  end

  it "ignores blocks that need a named parameter" do
    expect_no_offenses(<<~RUBY)
      formulae.each { |formula| install(formula) }
      sizes.each { |k, v| puts k, v }
      pairs.map { |k,| k }
      formulae.each { |f| f.deps.each { |dep| puts f, dep } }
      names.each { |n| n = n.to_s }
      names.each { |_| puts }
      names.each { puts _1 }
    RUBY
  end
end
