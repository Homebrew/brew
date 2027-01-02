# typed: true
# frozen_string_literal: true

require "rubocops/files"

RSpec.describe RuboCop::Cop::FormulaAudit::Files, :config do
  context "when auditing files" do
    it "reports an offense when the permissions are invalid" do
      filename = Formulary.core_path("test_formula")
      File.open(filename, "w") do |file|
        FileUtils.chmod "-rwx", filename

        expect_offense(<<~RUBY, file)
          class Foo < Formula
          ^^^^^^^^^^^^^^^^^^^ Incorrect file permissions (000): chmod a+r #{filename}
            url "https://brew.sh/foo-1.0.tgz"
          end
        RUBY
      end
    end

    it "reports an offense when the file is executable" do
      filename = Formulary.core_path("test_formula")
      File.open(filename, "w") do |file|
        FileUtils.chmod 0755, filename

        expect_offense(<<~RUBY, file)
          class Foo < Formula
          ^^^^^^^^^^^^^^^^^^^ Incorrect file permissions (755): chmod a-x #{filename}
            url "https://brew.sh/foo-1.0.tgz"
          end
        RUBY
      end
    end

    it "reports an offense when the file is other-writable" do
      filename = Formulary.core_path("test_formula")
      File.open(filename, "w") do |file|
        FileUtils.chmod 0666, filename

        expect_offense(<<~RUBY, file)
          class Foo < Formula
          ^^^^^^^^^^^^^^^^^^^ Incorrect file permissions (666): chmod o-w #{filename}
            url "https://brew.sh/foo-1.0.tgz"
          end
        RUBY
      end
    end
  end
end
