# typed: strict
# frozen_string_literal: true

require "rubocops/extend/attached_sigs"
require "test/support/helper/spec/shared_context/rspec_language_config"

RSpec.describe RuboCop::Cop::AttachedSigs do
  describe RuboCop::Cop::Style::AccessModifierDeclarations, :config do
    sig { returns(T::Hash[String, T::Boolean]) }
    let(:cop_config) { { "AllowModifiersOnSymbols" => false } }

    it "accepts `module_function` with a method" do
      expect_no_offenses(<<~RUBY)
        module Foo
          sig { void }
          module_function def foo; end
        end
      RUBY
    end

    it "moves signatures and comments to an existing section" do
      expect_offense(<<~RUBY)
        class Foo
          # Extracts metadata.
          sig { returns(String) }
          # Not cached.
          def metadata
            "foo"
          end
          private :metadata
          ^^^^^^^ `private` should not be inlined in method definitions.

          sig { void }
          def install; end

          private

          sig { void }
          def second; end
        end
      RUBY

      expect_correction(<<~RUBY)
        class Foo

          sig { void }
          def install; end

          private

          # Extracts metadata.
          sig { returns(String) }
          # Not cached.
          def metadata
            "foo"
          end

          sig { void }
          def second; end
        end
      RUBY
    end

    it "moves the signatures of several methods to a new section" do
      expect_offense(<<~RUBY)
        class Foo
          sig { void }
          def first; end

          def second; end
          private :first, :second
          ^^^^^^^ `private` should not be inlined in method definitions.
        end
      RUBY

      expect_correction(<<~RUBY)
        class Foo

        private

          sig { void }
          def first; end

          def second; end
        end
      RUBY
    end

    it "moves signatures above an inlined modifier" do
      expect_offense(<<~RUBY)
        class Foo
          sig { void }
          private def first; end
          ^^^^^^^ `private` should not be inlined in method definitions.

          private

          def second; end
        end
      RUBY

      expect_correction(<<~RUBY)
        class Foo

          private

          sig { void }
          def first; end

          def second; end
        end
      RUBY
    end

    it "moves trailing comments" do
      expect_offense(<<~RUBY)
        class Foo
          sig { void } # First signature.
          def first; end # First.
          private :first

          sig { void }
          private def second; end # Second.
          ^^^^^^^ `private` should not be inlined in method definitions.
        end
      RUBY

      expect_correction(<<~RUBY)
        class Foo

        private

          sig { void } # First signature.
          def first; end # First.

          sig { void }
          def second; end # Second.
        end
      RUBY
    end

    it "moves trailing comments with nested modifiers" do
      expect_offense(<<~RUBY)
        class Foo
          sig { void }
          private memoize def foo; end # Comment.
          ^^^^^^^ `private` should not be inlined in method definitions.
        end
      RUBY

      expect_correction(<<~RUBY)
        class Foo
        private

          sig { void }
          memoize def foo; end # Comment.
        end
      RUBY
    end

    it "moves heredocs", :ruby40 do
      expect_offense(<<~RUBY)
        class Foo
          sig { returns(String) }
          def first = <<~EOS
            first
          EOS
          private :first
          ^^^^^^^ `private` should not be inlined in method definitions.

          private

          def second; end
        end
      RUBY

      expect_correction(<<~RUBY)
        class Foo

          private

          sig { returns(String) }
          def first = <<~EOS
            first
          EOS

          def second; end
        end
      RUBY
    end
  end

  describe RuboCop::Cop::Layout::ClassStructure, :config do
    sig { returns(T::Hash[String, T.any(T::Hash[String, T.anything], T::Array[String])]) }
    let(:cop_config) do
      { "Categories" => {}, "ExpectedOrder" => ["public_class_methods", "public_methods", "private_methods"] }
    end

    it "moves signatures and comments with their methods" do
      expect_offense(<<~RUBY)
        class Foo
          # Installs.
          sig { void }
          def install; end

          # Builds.
          sig { void }
          def self.build; end
          ^^^^^^^^^^^^^^^^^^^ `public_class_methods` is supposed to appear before `public_methods`.
        end
      RUBY

      expect_correction(<<~RUBY)
        class Foo
          # Builds.
          sig { void }
          def self.build; end

          # Installs.
          sig { void }
          def install; end
        end
      RUBY
    end

    it "moves class methods above the `private` section" do
      expect_offense(<<~RUBY)
        class Foo
          # Not part of the interface.
          private

          sig { returns(String) }
          attr_reader :name

          sig { void }
          def install; end

          sig { void }
          def self.build; end
          ^^^^^^^^^^^^^^^^^^^ `public_class_methods` is supposed to appear before `private_methods`.

          sig { void }
          def second; end

          sig { void }
          def self.fetch; end
          ^^^^^^^^^^^^^^^^^^^ `public_class_methods` is supposed to appear before `private_methods`.
        end
      RUBY

      expect_correction(<<~RUBY)
        class Foo
          sig { void }
          def self.build; end

          sig { void }
          def self.fetch; end

          # Not part of the interface.
          private

          sig { returns(String) }
          attr_reader :name

          sig { void }
          def install; end

          sig { void }
          def second; end
        end
      RUBY
    end
  end

  describe RuboCop::Cop::Layout::EmptyLineBetweenDefs, :config do
    it "adds a line above a signature" do
      expect_offense(<<~RUBY)
        class Foo
          def first
            1
          end
          # Second.
          sig { void }
          def second
          ^^^^^^^^^^ Expected 1 empty line between method definitions; found 0.
            2
          end

          sig { void }
          def third
            3
          end
        end
      RUBY

      expect_correction(<<~RUBY)
        class Foo
          def first
            1
          end

          # Second.
          sig { void }
          def second
            2
          end

          sig { void }
          def third
            3
          end
        end
      RUBY
    end
  end

  describe RuboCop::Cop::Lint::UselessMethodDefinition, :config do
    it "removes signatures" do
      expect_offense(<<~RUBY)
        class Foo
          sig { void }
          def first
          ^^^^^^^^^ Useless method definition detected.
            super
          end

          sig { void }
          private def second
                  ^^^^^^^^^^ Useless method definition detected.
            super
          end

          sig { void }
          def third; end
        end
      RUBY

      expect_correction(<<~RUBY)
        class Foo




          sig { void }
          def third; end
        end
      RUBY
    end
  end

  describe RuboCop::Cop::Style::RedundantInitialize, :config do
    it "removes signatures" do
      expect_offense(<<~RUBY)
        class Foo
          sig { void }
          def initialize
          ^^^^^^^^^^^^^^ Remove unnecessary empty `initialize` method.
          end

          sig { void }
          def second; end
        end
      RUBY

      expect_correction(<<~RUBY)
        class Foo

          sig { void }
          def second; end
        end
      RUBY
    end
  end

  describe RuboCop::Cop::Style::BisectedAttrAccessor, :config do
    it "keeps the reader's signature only" do
      expect_offense(<<~RUBY)
        class Foo
          sig { params(bar: Integer).returns(Integer) }
          attr_writer :bar
                      ^^^^ Combine both accessors into `attr_accessor :bar`.

          sig { returns(Integer) }
          attr_reader :bar
                      ^^^^ Combine both accessors into `attr_accessor :bar`.
        end
      RUBY

      expect_correction(<<~RUBY)
        class Foo

          sig { returns(Integer) }
          attr_accessor :bar
        end
      RUBY
    end
  end

  describe RuboCop::Cop::Style::ClassMethodsDefinitions, :config do
    sig { returns(T::Hash[String, String]) }
    let(:cop_config) { { "EnforcedStyle" => "def_self" } }

    it "moves signatures and comments out of `class << self`" do
      expect_offense(<<~RUBY)
        class Foo
          class << self
          ^^^^^^^^^^^^^ Do not define public methods within class << self.
            # Builds.
            sig { void }
            def build; end

            sig { void }
            def fetch; end
          end
        end
      RUBY

      expect_correction(<<~RUBY)
        class Foo
          # Builds.
          sig { void }
          def self.build; end

          sig { void }
          def self.fetch; end
        end
      RUBY
    end

    it "keeps a `class << self` with other contents" do
      expect_offense(<<~RUBY)
        class Foo
          class << self
          ^^^^^^^^^^^^^ Do not define public methods within class << self.
            sig { returns(String) }
            attr_reader :name

            sig { void }
            def build; end
          end
        end
      RUBY

      expect_correction(<<~RUBY)
        class Foo
          class << self
            sig { returns(String) }
            attr_reader :name

          end

          sig { void }
          def self.build; end
        end
      RUBY
    end
  end

  describe RuboCop::Cop::RSpec::LeadingSubject, :config do
    include_context "with RSpec language config"

    it "moves signatures" do
      expect_offense(<<~RUBY)
        RSpec.describe Foo do
          sig { returns(Integer) }
          let(:first) { 1 }

          # The subject.
          sig { returns(String) }
          subject(:foo) { "foo" }
          ^^^^^^^^^^^^^^^^^^^^^^^ Declare `subject` above any other `let` declarations.
        end
      RUBY

      expect_correction(<<~RUBY)
        RSpec.describe Foo do

          # The subject.
          sig { returns(String) }
          subject(:foo) { "foo" }
          sig { returns(Integer) }
          let(:first) { 1 }

        end
      RUBY
    end
  end

  describe RuboCop::Cop::RSpec::LetBeforeExamples, :config do
    include_context "with RSpec language config"

    it "moves signatures" do
      expect_offense(<<~RUBY)
        RSpec.describe Foo do
          it { is_expected.to be_nil }

          sig { returns(Integer) }
          let(:first) { 1 }
          ^^^^^^^^^^^^^^^^^ Move `let` before the examples in the group.
        end
      RUBY

      expect_correction(<<~RUBY)
        RSpec.describe Foo do

          sig { returns(Integer) }
          let(:first) { 1 }
          it { is_expected.to be_nil }

        end
      RUBY
    end
  end

  describe RuboCop::Cop::RSpec::ScatteredLet, :config do
    include_context "with RSpec language config"

    it "allows signatures between `let`s" do
      expect_no_offenses(<<~RUBY)
        RSpec.describe Foo do
          sig { returns(Integer) }
          let(:first) { 1 }

          sig { returns(Integer) }
          let(:second) { 2 }

          let(:third) { 3 }
        end
      RUBY
    end

    it "moves signatures" do
      expect_offense(<<~RUBY)
        RSpec.describe Foo do
          sig { returns(Integer) }
          let(:first) { 1 }

          before { first }

          sig { returns(Integer) }
          let(:second) { 2 }
          ^^^^^^^^^^^^^^^^^^ Group all let/let! blocks in the example group together.

          sig { returns(Integer) }
          let(:third) { 3 }
          ^^^^^^^^^^^^^^^^^ Group all let/let! blocks in the example group together.
        end
      RUBY

      expect_correction(<<~RUBY)
        RSpec.describe Foo do
          sig { returns(Integer) }
          let(:first) { 1 }

          sig { returns(Integer) }
          let(:second) { 2 }

          sig { returns(Integer) }
          let(:third) { 3 }

          before { first }


        end
      RUBY
    end
  end
end
