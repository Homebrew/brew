# typed: strict
# frozen_string_literal: true

require "rubocops/lines"

RSpec.describe RuboCop::Cop::FormulaAudit::AssertStatements, :config do
  context "when auditing formula assertions" do
    it "reports an offense when assert ... include is used" do
      expect_offense(<<~RUBY)
        class Foo < Formula
          desc "foo"
          url 'https://brew.sh/foo-1.0.tgz'
          assert File.read("inbox").include?("Sample message 1")
                 ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ Use `assert_match` instead of `assert ...include?`
        end
      RUBY
    end

    it "reports an offense when assert ... exist? is used without a negation" do
      expect_offense(<<~RUBY)
        class Foo < Formula
          desc "foo"
          url 'https://brew.sh/foo-1.0.tgz'
          assert File.exist? "default.ini"
                 ^^^^^^^^^^^^^^^^^^^^^^^^^ Use `assert_path_exists <path_to_file>` instead of `assert File.exist? "default.ini"`
        end
      RUBY
    end

    it "reports an offense when assert ... exist? is used with a negation" do
      expect_offense(<<~RUBY)
        class Foo < Formula
          desc "foo"
          url 'https://brew.sh/foo-1.0.tgz'
          assert !File.exist?("default.ini")
                 ^^^^^^^^^^^^^^^^^^^^^^^^^^^ Use `refute_path_exists <path_to_file>` instead of `assert !File.exist?("default.ini")`
        end
      RUBY
    end

    it "reports an offense when assert ... executable? is used without a negation" do
      expect_offense(<<~RUBY)
        class Foo < Formula
          desc "foo"
          url 'https://brew.sh/foo-1.0.tgz'
          assert File.executable? f
                 ^^^^^^^^^^^^^^^^^^ Use `assert_predicate <path_to_file>, :executable?` instead of `assert File.executable? f`
        end
      RUBY
    end

    it "reports an offense when assert_equal is used with a nil expected value" do
      expect_offense(<<~RUBY)
        class Foo < Formula
          desc "foo"
          url 'https://brew.sh/foo-1.0.tgz'
          assert_equal nil, output
          ^^^^^^^^^^^^^^^^^^^^^^^^ Use `assert_nil` instead of `assert_equal` with a nil expected value
        end
      RUBY
    end

    it "reports and corrects an offense when assert_predicate is used with `:exist?`" do
      expect_offense(<<~RUBY)
        class Foo < Formula
          desc "foo"
          url 'https://brew.sh/foo-1.0.tgz'
          assert_predicate bin/"foo", :exist?
          ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ Use `assert_path_exists <path_to_file>` instead of `assert_predicate bin/"foo", :exist?`
          assert_predicate bin/"bar", :exist?, "bar is missing"
          ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ Use `assert_path_exists <path_to_file>` instead of `assert_predicate bin/"bar", :exist?, "bar is missing"`
          assert_predicate bin/"baz", :executable?
        end
      RUBY

      expect_correction(<<~RUBY)
        class Foo < Formula
          desc "foo"
          url 'https://brew.sh/foo-1.0.tgz'
          assert_path_exists bin/"foo"
          assert_path_exists bin/"bar", "bar is missing"
          assert_predicate bin/"baz", :executable?
        end
      RUBY
    end

    it "reports and corrects an offense when refute_predicate is used with `:exist?`" do
      expect_offense(<<~RUBY)
        class Foo < Formula
          desc "foo"
          url 'https://brew.sh/foo-1.0.tgz'
          refute_predicate bin/"foo", :exist?
          ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ Use `refute_path_exists <path_to_file>` instead of `refute_predicate bin/"foo", :exist?`
          refute_predicate bin/"bar", :exist?, "bar is present"
          ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ Use `refute_path_exists <path_to_file>` instead of `refute_predicate bin/"bar", :exist?, "bar is present"`
          refute_predicate bin/"baz", :executable?
        end
      RUBY

      expect_correction(<<~RUBY)
        class Foo < Formula
          desc "foo"
          url 'https://brew.sh/foo-1.0.tgz'
          refute_path_exists bin/"foo"
          refute_path_exists bin/"bar", "bar is present"
          refute_predicate bin/"baz", :executable?
        end
      RUBY
    end
  end
end
