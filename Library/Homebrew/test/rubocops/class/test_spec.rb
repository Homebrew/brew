# typed: true
# frozen_string_literal: true

require "rubocops/class"

RSpec.describe RuboCop::Cop::FormulaAudit::Test, :config do
  it "reports an offense when there is no test block" do
    expect_offense(<<~RUBY)
      class Foo < Formula
      ^^^^^^^^^^^^^^^^^^^ A `test do` test block should be added
        url 'https://brew.sh/foo-1.0.tgz'
      end
    RUBY
  end

  it "reports no offenses when there is no test block and formula is disabled" do
    expect_no_offenses(<<~RUBY)
      class Foo < Formula
        url 'https://brew.sh/foo-1.0.tgz'

        disable! date: "2024-07-03", because: :unsupported
      end
    RUBY
  end

  it "allows existing resources inside test blocks without a strict audit" do
    expect_no_offenses(<<~RUBY)
      class Foo < Formula
        url "https://brew.sh/foo-1.0.tar.gz"

        test do
          resource "fixture" do
            url "https://example.com/fixture.tar.gz"
          end
          resource("fixture").stage testpath
        end
      end
    RUBY
  end

  it "reports and corrects an offense when /usr/local/bin is found in test calls" do
    expect_offense(<<~'RUBY')
      class Foo < Formula
        url 'https://brew.sh/foo-1.0.tgz'

        test do
          system "/usr/local/bin/test"
                 ^^^^^^^^^^^^^^^^^^^^^ Use `#{bin}` instead of `/usr/local/bin` in `system`
        end
      end
    RUBY

    expect_correction(<<~'RUBY')
      class Foo < Formula
        url 'https://brew.sh/foo-1.0.tgz'

        test do
          system "#{bin}/test"
        end
      end
    RUBY
  end

  it "reports and corrects an offense when passing 0 as the second parameter to shell_output" do
    expect_offense(<<~'RUBY')
      class Foo < Formula
        url 'https://brew.sh/foo-1.0.tgz'

        test do
          shell_output("#{bin}/test", 0)
                                      ^ Passing 0 to `shell_output` is redundant
        end
      end
    RUBY

    expect_correction(<<~'RUBY')
      class Foo < Formula
        url 'https://brew.sh/foo-1.0.tgz'

        test do
          shell_output("#{bin}/test")
        end
      end
    RUBY
  end

  it "reports no offenses when a test call has no arguments" do
    expect_no_offenses(<<~RUBY)
      class Foo < Formula
        url 'https://brew.sh/foo-1.0.tgz'

        test do
          system
        end
      end
    RUBY
  end

  it "reports an offense when there is an empty test block" do
    expect_offense(<<~RUBY)
      class Foo < Formula
        url 'https://brew.sh/foo-1.0.tgz'

        test do
        ^^^^^^^ `test do` should not be empty
        end
      end
    RUBY
  end

  it "reports an offense when test is falsely true" do
    expect_offense(<<~RUBY)
      class Foo < Formula
        url 'https://brew.sh/foo-1.0.tgz'

        test do
        ^^^^^^^ `test do` should contain a real test
          true
        end
      end
    RUBY
  end
end
