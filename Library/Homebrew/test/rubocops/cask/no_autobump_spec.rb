# typed: strict
# frozen_string_literal: true

require "rubocops/rubocop-cask"

RSpec.describe RuboCop::Cop::Cask::NoAutobump, :config do
  it "flags an explicit exclusion in a fork of homebrew-cask" do
    expect_offense <<~RUBY, "/Taps/example/homebrew-cask/Casks/f/foo.rb"
      cask "foo" do
        no_autobump! because: :bumped_by_upstream
        ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ `no_autobump!` can only be used in official Homebrew taps.
      end
    RUBY
  end

  it "flags a conditional exclusion in an unofficial tap" do
    expect_offense <<~RUBY, "/Taps/example/homebrew-cask/Casks/f/foo.rb"
      cask "foo" do
        no_autobump! because: :bumped_by_upstream if OS.mac?
        ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ `no_autobump!` can only be used in official Homebrew taps.
      end
    RUBY
  end

  it "flags an exclusion on the cask itself and allows calls on other receivers" do
    expect_offense <<~RUBY, "/Taps/example/homebrew-cask/Casks/f/foo.rb"
      cask "foo" do
        other.no_autobump! because: :bumped_by_upstream
        self.no_autobump! because: :bumped_by_upstream
        ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ `no_autobump!` can only be used in official Homebrew taps.
      end
    RUBY
  end

  it "reports no offenses if `reason` is acceptable" do
    expect_no_offenses <<~RUBY, "/Taps/homebrew/homebrew-cask/Casks/f/foo.rb"
      cask 'foo' do
        no_autobump! because: "some reason"
      end
    RUBY
  end

  it "checks the reason inside an architecture block in an official tap" do
    expect_offense <<~RUBY, "/Taps/homebrew/homebrew-cask/Casks/f/foo.rb"
      cask "foo" do
        on_arm do
          no_autobump! because: :extract_plist
                                ^^^^^^^^^^^^^^ `:extract_plist` reason should not be used
        end
      end
    RUBY
  end

  it "reports no offenses if `reason` is acceptable as a symbol" do
    expect_no_offenses <<~RUBY
      cask 'foo' do
        no_autobump! because: :bumped_by_upstream
      end
    RUBY
  end

  it "reports an offense if `reason` is absent" do
    expect_offense <<~RUBY
      cask 'foo' do
        no_autobump!
        ^^^^^^^^^^^^ Add a reason for exclusion from autobump: `no_autobump! because: "..."`
      end
    RUBY
  end

  it "reports an offense if `reason` should not be set manually" do
    expect_offense <<~RUBY
      cask 'foo' do
        no_autobump! because: :extract_plist
                              ^^^^^^^^^^^^^^ `:extract_plist` reason should not be used
      end
    RUBY
  end

  it "reports and corrects an offense if `reason` starts with 'it'" do
    expect_offense <<~RUBY
      cask 'foo' do
        no_autobump! because: 'it needs "Example"' if OS.mac?
                              ^^^^^^^^^^^^^^^^^^^^ Do not start the reason with `it`
      end
    RUBY

    expect_correction <<~'RUBY'
      cask 'foo' do
        no_autobump! because: "needs \"Example\"" if OS.mac?
      end
    RUBY
  end

  it "reports and corrects an offense if `reason` ends with a period" do
    expect_offense <<~RUBY
      cask 'foo' do
        no_autobump! because: 'needs "Example".'
                              ^^^^^^^^^^^^^^^^^^ Do not end the reason with a punctuation mark
      end
    RUBY

    expect_correction <<~'RUBY'
      cask 'foo' do
        no_autobump! because: "needs \"Example\""
      end
    RUBY
  end

  it "reports and corrects an offense if `reason` ends with an exclamation point" do
    expect_offense <<~RUBY
      cask 'foo' do
        no_autobump! because: "does something!"
                              ^^^^^^^^^^^^^^^^^ Do not end the reason with a punctuation mark
      end
    RUBY

    expect_correction <<~RUBY
      cask 'foo' do
        no_autobump! because: "does something"
      end
    RUBY
  end

  it "reports and corrects an offense if `reason` ends with a question mark" do
    expect_offense <<~RUBY
      cask 'foo' do
        no_autobump! because: "does something?"
                              ^^^^^^^^^^^^^^^^^ Do not end the reason with a punctuation mark
      end
    RUBY

    expect_correction <<~RUBY
      cask 'foo' do
        no_autobump! because: "does something"
      end
    RUBY
  end
end
