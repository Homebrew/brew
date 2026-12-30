# typed: strict
# frozen_string_literal: true

require "rubocops/lines"

RSpec.describe RuboCop::Cop::FormulaAudit::PyoxidizerCheck, :config do
  context "when auditing formula dependencies" do
    it "reports an offense when a homebrew/core formula depends on `pyoxidizer`" do
      expect_offense(<<~RUBY, "/homebrew-core/Formula/foo.rb")
        class Foo < Formula
          desc "foo"
          url 'https://brew.sh/foo-1.0.tgz'

          depends_on "pyoxidizer" => :build
          ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ Formulae in homebrew/core should not use `depends_on "pyoxidizer" => :build`.
        end
      RUBY
    end

    it "reports no offenses when a homebrew/core formula does not depend on `pyoxidizer`" do
      expect_no_offenses(<<~RUBY, "/homebrew-core/Formula/foo.rb")
        class Foo < Formula
          desc "foo"
          url 'https://brew.sh/foo-1.0.tgz'

          depends_on "python" => :build
        end
      RUBY
    end

    it "reports no offenses when a formula outside homebrew/core depends on `pyoxidizer`" do
      expect_no_offenses(<<~RUBY)
        class Foo < Formula
          desc "foo"
          url 'https://brew.sh/foo-1.0.tgz'

          depends_on "pyoxidizer" => :build
        end
      RUBY
    end
  end
end
