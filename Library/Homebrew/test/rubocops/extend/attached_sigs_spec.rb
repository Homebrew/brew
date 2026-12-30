# typed: strict
# frozen_string_literal: true

require "rubocops/extend/attached_sigs"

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
      {
        "Categories"    => {},
        "ExpectedOrder" => %w[public_class_methods public_methods private_class_methods private_methods],
      }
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

    it "moves class methods in modules" do
      expect_offense(<<~RUBY)
        module Foo
          sig { void }
          private_class_method def self.install; end

          sig { void }
          def self.build; end
          ^^^^^^^^^^^^^^^^^^^ `public_class_methods` is supposed to appear before `private_class_methods`.
        end
      RUBY

      expect_correction(<<~RUBY)
        module Foo
          sig { void }
          def self.build; end

          sig { void }
          private_class_method def self.install; end
        end
      RUBY
    end
  end
end
