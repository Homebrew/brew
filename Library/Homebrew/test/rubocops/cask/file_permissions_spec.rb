# typed: strict
# frozen_string_literal: true

require "rubocops/rubocop-cask"

RSpec.describe RuboCop::Cop::Cask::FilePermissions, :config do
  sig { returns(Pathname) }
  let(:cask_path) { mktmpdir/"foo.rb" }

  before do
    ENV.delete("CODESPACES")
    ENV.delete("HOMEBREW_CODESPACES")
    FileUtils.touch cask_path
  end

  it "reports an offense when the cask file is executable" do
    cask_path.chmod 0755

    expect_offense(<<~RUBY, cask_path.to_s)
      cask "foo" do
      ^^^^^^^^^^ Incorrect file permissions (755): chmod a-x #{cask_path}
        url "https://example.com/foo.zip"
      end
    RUBY
  end

  it "reports an offense when the cask file is not user-writable" do
    cask_path.chmod 0444

    expect_offense(<<~RUBY, cask_path.to_s)
      cask "foo" do
      ^^^^^^^^^^ Incorrect file permissions (444): chmod u+w #{cask_path}
        url "https://example.com/foo.zip"
      end
    RUBY
  end

  it "reports an offense when the cask file is other-writable" do
    cask_path.chmod 0646

    expect_offense(<<~RUBY, cask_path.to_s)
      cask "foo" do
      ^^^^^^^^^^ Incorrect file permissions (646): chmod o-w #{cask_path}
        url "https://example.com/foo.zip"
      end
    RUBY
  end

  it "accepts a cask file with correct permissions" do
    cask_path.chmod 0644

    expect_no_offenses(<<~RUBY, cask_path.to_s)
      cask "foo" do
        url "https://example.com/foo.zip"
      end
    RUBY
  end

  context "when in Codespaces" do
    before { ENV["HOMEBREW_CODESPACES"] = "true" }

    it "reports an offense when the cask file is executable" do
      cask_path.chmod 0777

      expect_offense(<<~RUBY, cask_path.to_s)
        cask "foo" do
        ^^^^^^^^^^ Incorrect file permissions (777): chmod a-x #{cask_path}
          url "https://example.com/foo.zip"
        end
      RUBY
    end

    it "accepts a cask file that is other-writable" do
      cask_path.chmod 0666

      expect_no_offenses(<<~RUBY, cask_path.to_s)
        cask "foo" do
          url "https://example.com/foo.zip"
        end
      RUBY
    end
  end
end
