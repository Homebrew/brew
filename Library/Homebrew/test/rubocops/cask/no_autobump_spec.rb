# typed: strict
# frozen_string_literal: true

require "rubocops/rubocop-cask"

RSpec.describe RuboCop::Cop::Cask::NoAutobump, :config do
  it "flags an explicit exclusion in a fork of homebrew-cask" do
    expect_offense <<~RUBY, "/Taps/homebrew/homebrew-brew/Library/Taps/example.dev/homebrew-cask/Casks/f/foo.rb"
      cask "foo" do
        no_autobump! because: :bumped_by_upstream
        ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ `no_autobump!` can only be used in official Homebrew taps.
      end
    RUBY
  end

  it "flags a conditional exclusion in an unofficial tap" do
    expect_offense <<~RUBY, "/Taps/example/homebrew-tools.extra/Casks/f/foo.rb"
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
    expect_no_offenses <<~RUBY, "/Taps/work/brew/Library/Taps/homebrew/homebrew-tools.extra/Casks/f/foo.rb"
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
        no_autobump! because: 'it needs "CaféApp"' if OS.mac?
                              ^^^^^^^^^^^^^^^^^^^^ Do not start the reason with `it`
      end
    RUBY

    expect_correction <<~'RUBY'
      cask 'foo' do
        no_autobump! because: "needs \"CaféApp\"" if OS.mac?
      end
    RUBY
  end

  it "reports and corrects an offense if `reason` ends with a period" do
    expect_offense <<~RUBY
      cask 'foo' do
        no_autobump! because: 'needs "CaféApp".'
                              ^^^^^^^^^^^^^^^^^^ Do not end the reason with a punctuation mark
      end
    RUBY

    expect_correction <<~'RUBY'
      cask 'foo' do
        no_autobump! because: "needs \"CaféApp\""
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

  it "checks a safe-navigation declaration on the cask" do
    expect_offense <<~RUBY, "/Taps/example/homebrew-cask/Casks/f/foo.rb"
      cask "foo" do
        self&.no_autobump! because: :bumped_by_upstream
        ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ `no_autobump!` can only be used in official Homebrew taps.
      end
    RUBY
  end

  it "reports a heredoc reason without rewriting its opener" do
    expect_offense <<~RUBY
      cask "foo" do
        on_arm do
          no_autobump! because: <<~WHY
                                ^^^^^^ Do not start the reason with `it`
            it needs a manual update
          WHY
        end
      end
    RUBY

    expect_no_corrections
  end

  it "reports the tap restriction for a bare declaration in a fork" do
    expect_offense <<~RUBY, "/Taps/example/homebrew-cask/Casks/f/foo.rb"
      cask "foo" do
        no_autobump!
        ^^^^^^^^^^^^ `no_autobump!` can only be used in official Homebrew taps.
      end
    RUBY
  end
end
