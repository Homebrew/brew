# typed: strict
# frozen_string_literal: true

require "rubocops/inline_private_class_method"

RSpec.describe RuboCop::Cop::Homebrew::InlinePrivateClassMethod, :config do
  it "corrects a method named after its definition" do
    expect_offense(<<~RUBY)
      module Foo
        # Installs.
        sig { void }
        def self.install
          fetch
        end
        private_class_method :install
        ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ Use `private_class_method` inline, e.g. `private_class_method def self.foo`.

        def self.fetch; end
      end
    RUBY

    expect_correction(<<~RUBY)
      module Foo
        # Installs.
        sig { void }
        private_class_method def self.install
          fetch
        end

        def self.fetch; end
      end
    RUBY
  end

  it "corrects several methods" do
    expect_offense(<<~RUBY)
      class Foo
        def self.install; end
        def self.fetch; end
        def self.build; end
        private_class_method :install, :fetch
        ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ Use `private_class_method` inline, e.g. `private_class_method def self.foo`.
      end
    RUBY

    expect_correction(<<~RUBY)
      class Foo
        private_class_method def self.install; end
        private_class_method def self.fetch; end
        def self.build; end
      end
    RUBY
  end

  it "does not correct methods that are not all defined in the same body" do
    expect_offense(<<~RUBY)
      class Foo
        def self.install; end
        private_class_method :install, :new
        ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ Use `private_class_method` inline, e.g. `private_class_method def self.foo`.
      end
    RUBY

    expect_no_corrections
  end

  it "allows inline uses" do
    expect_no_offenses(<<~RUBY)
      class Foo
        private_class_method def self.install; end
      end
    RUBY
  end

  it "allows methods that are not defined with `def self.`" do
    expect_no_offenses(<<~RUBY)
      module Foo
        def cache; end
        private_class_method :cache

        module_function def fetch; end
        private_class_method :fetch
      end
    RUBY
  end
end
