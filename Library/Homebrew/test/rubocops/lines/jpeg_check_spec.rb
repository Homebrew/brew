# typed: strict
# frozen_string_literal: true

require "rubocops/lines"

RSpec.describe RuboCop::Cop::FormulaAudit::JpegCheck, :config do
  context "when auditing jpeg dependencies in homebrew/core" do
    it "reports and corrects an offense when a formula depends on `jpeg`" do
      expect_offense(<<~RUBY, "/homebrew-core/Formula/foo.rb")
        class Foo < Formula
          desc "foo"
          url "https://brew.sh/foo-1.0.tgz"

          depends_on "jpeg" => :build
          ^^^^^^^^^^^^^^^^^^^^^^^^^^^ Formulae in homebrew/core should use `depends_on "jpeg-turbo"` instead of `depends_on "jpeg"`.
          depends_on "jpeg"
          ^^^^^^^^^^^^^^^^^ Formulae in homebrew/core should use `depends_on "jpeg-turbo"` instead of `depends_on "jpeg"`.
        end
      RUBY

      expect_correction(<<~RUBY)
        class Foo < Formula
          desc "foo"
          url "https://brew.sh/foo-1.0.tgz"

          depends_on "jpeg-turbo" => :build
          depends_on "jpeg-turbo"
        end
      RUBY
    end
  end
end
