# typed: true
# frozen_string_literal: true

require "rubocops/livecheck"

RSpec.describe RuboCop::Cop::FormulaAudit::LivecheckUrlSymbol, :config do
  it "reports an offense when the `url` specified in the `livecheck` block is identical to a formula URL" do
    expect_offense(<<~RUBY)
      class Foo < Formula
        url "https://brew.sh/foo-1.0.tgz"

        livecheck do
          url "https://brew.sh/foo-1.0.tgz"
          ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ Use `url :stable`
        end
      end
    RUBY

    expect_correction(<<~RUBY)
      class Foo < Formula
        url "https://brew.sh/foo-1.0.tgz"

        livecheck do
          url :stable
        end
      end
    RUBY
  end

  it "reports an offense when the `url` specified in the `livecheck` block is identical to a `head` block URL" do
    expect_offense(<<~RUBY)
      class Foo < Formula
        url "https://brew.sh/foo-1.0.tgz"

        livecheck do
          url "https://github.com/Homebrew/foo.git"
          ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ Use `url :head`
        end

        head do
          url "https://github.com/Homebrew/foo.git", branch: "main"
        end
      end
    RUBY

    expect_correction(<<~RUBY)
      class Foo < Formula
        url "https://brew.sh/foo-1.0.tgz"

        livecheck do
          url :head
        end

        head do
          url "https://github.com/Homebrew/foo.git", branch: "main"
        end
      end
    RUBY
  end

  it "reports no offenses when the `url` specified in the `livecheck` block is not identical to a formula URL" do
    expect_no_offenses(<<~RUBY)
      class Foo < Formula
        url "https://brew.sh/foo-1.0.tgz"

        livecheck do
          url "https://brew.sh/foo/releases/"
        end
      end
    RUBY
  end

  it "reports no offenses when a HEAD-only formula's `livecheck` block `url` is not identical to a formula URL" do
    expect_no_offenses(<<~RUBY)
      class Foo < Formula
        head "https://github.com/Homebrew/foo.git"

        livecheck do
          url "https://brew.sh/foo/releases/"
        end
      end
    RUBY
  end

  it "reports an offense when the `livecheck` block `url` of a formula with a `head` block is its homepage" do
    expect_offense(<<~RUBY)
      class Foo < Formula
        homepage "https://brew.sh/foo"
        url "https://brew.sh/foo-1.0.tgz"

        head do
          url "https://github.com/Homebrew/foo.git", branch: "main"
        end

        livecheck do
          url "https://brew.sh/foo"
          ^^^^^^^^^^^^^^^^^^^^^^^^^ Use `url :homepage`
        end
      end
    RUBY
  end

  it "reports an offense when the `livecheck` block `url` of a formula without a literal `url` is its homepage" do
    expect_offense(<<~RUBY)
      class Foo < Formula
        homepage "https://brew.sh/foo"
        url FOO_URL

        livecheck do
          url "https://brew.sh/foo"
          ^^^^^^^^^^^^^^^^^^^^^^^^^ Use `url :homepage`
        end
      end
    RUBY
  end
end
