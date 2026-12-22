# typed: strict
# frozen_string_literal: true

require "rubocops/rubocop-cask"

RSpec.describe RuboCop::Cop::Cask::Sha256ArchOrder, :config do
  it "accepts keys in the canonical order" do
    expect_no_offenses(<<~RUBY)
      cask "foo" do
        sha256 arm:          "arm",
               intel:        "intel",
               arm64_linux:  "arm64_linux",
               x86_64_linux: "x86_64_linux"
      end
    RUBY
  end

  it "accepts a single checksum" do
    expect_no_offenses(<<~RUBY)
      cask "foo" do
        sha256 "abc"
      end
    RUBY
  end

  it "registers an offense and corrects Linux keys in the wrong order" do
    expect_offense(<<~RUBY)
      cask "foo" do
        sha256 x86_64_linux: "x86_64_linux",
        ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ `sha256` architecture keys should be ordered: arm, intel (or x86_64), arm64_linux, x86_64_linux
               arm64_linux:  "arm64_linux"
      end
    RUBY

    expect_correction(<<~RUBY)
      cask "foo" do
        sha256 arm64_linux:  "arm64_linux",
               x86_64_linux: "x86_64_linux"
      end
    RUBY
  end

  it "registers an offense and corrects macOS keys listed after Linux keys" do
    expect_offense(<<~RUBY)
      cask "foo" do
        sha256 x86_64_linux: "x86_64_linux",
        ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ `sha256` architecture keys should be ordered: arm, intel (or x86_64), arm64_linux, x86_64_linux
               arm:          "arm"
      end
    RUBY

    expect_correction(<<~RUBY)
      cask "foo" do
        sha256 arm:          "arm",
               x86_64_linux: "x86_64_linux"
      end
    RUBY
  end

  it "registers offenses and corrects within `on_macos` and `on_linux` blocks" do
    expect_offense(<<~RUBY)
      cask "foo" do
        on_macos do
          sha256 intel: "intel",
          ^^^^^^^^^^^^^^^^^^^^^^ `sha256` architecture keys should be ordered: arm, intel (or x86_64), arm64_linux, x86_64_linux
                 arm:   "arm"
        end

        on_linux do
          sha256 x86_64_linux: "x86_64_linux",
          ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ `sha256` architecture keys should be ordered: arm, intel (or x86_64), arm64_linux, x86_64_linux
                 arm64_linux:  "arm64_linux"
        end
      end
    RUBY

    expect_correction(<<~RUBY)
      cask "foo" do
        on_macos do
          sha256 arm:   "arm",
                 intel: "intel"
        end

        on_linux do
          sha256 arm64_linux:  "arm64_linux",
                 x86_64_linux: "x86_64_linux"
        end
      end
    RUBY
  end
end
