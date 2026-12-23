# typed: strict
# frozen_string_literal: true

require "rubocops/rubocop-cask"

RSpec.describe RuboCop::Cop::Cask::UnsupportedPlatformChecksum, :config do
  test_each([
    "depends_on :macos",
    "depends_on macos: :monterey",
    "depends_on maximum_macos: :sequoia",
    "depends_on arch: :arm64, macos: :monterey",
  ]) do |dependency|
    it "reports Linux checksums with a top-level `#{dependency}`" do
      expect_offense <<~RUBY
        cask "foo" do
          sha256 arm:          "a",
                 intel:        "b",
                 arm64_linux:  "c",
                 ^^^^^^^^^^^^^^^^^ Linux checksum in a cask that requires macOS. Remove it or, if the cask supports Linux, remove `depends_on :macos` or move a versioned macOS dependency to `on_macos`.
                 x86_64_linux: "d"
                 ^^^^^^^^^^^^^^^^^ Linux checksum in a cask that requires macOS. Remove it or, if the cask supports Linux, remove `depends_on :macos` or move a versioned macOS dependency to `on_macos`.

          #{dependency}
        end
      RUBY
    end
  end

  test_each(["depends_on :linux", "depends_on linux: :any"]) do |dependency|
    it "reports macOS checksums with a top-level `#{dependency}`" do
      expect_offense <<~RUBY
        cask "foo" do
          sha256 arm:          "a",
                 ^^^^^^^^^^^^^^^^^ macOS checksum in a cask that requires Linux. Remove it or, if the cask supports macOS, remove the Linux dependency.
                 x86_64:       "b",
                 ^^^^^^^^^^^^^^^^^ macOS checksum in a cask that requires Linux. Remove it or, if the cask supports macOS, remove the Linux dependency.
                 x86_64_linux: "c"

          #{dependency}
        end
      RUBY
    end
  end

  it "reports checksums inside blocks for the unsupported operating system" do
    expect_offense <<~RUBY
      cask "foo" do
        on_macos do
          sha256 "a"
        end
        on_linux do
          on_arm do
            sha256 "b"
            ^^^^^^^^^^ Linux checksum in a cask that requires macOS. Remove it or, if the cask supports Linux, remove `depends_on :macos` or move a versioned macOS dependency to `on_macos`.
          end
        end

        depends_on macos: :monterey
      end
      cask "bar" do
        on_ventura :or_newer do
          sha256 "a"
          ^^^^^^^^^^ macOS checksum in a cask that requires Linux. Remove it or, if the cask supports macOS, remove the Linux dependency.
        end

        depends_on :linux
      end
    RUBY
  end

  it "only reports the architecture whose block requires macOS" do
    expect_offense <<~RUBY
      cask "foo" do
        sha256 arm:          "a",
               intel:        "b",
               arm64_linux:  "c",
               ^^^^^^^^^^^^^^^^^ Linux checksum in a cask that requires macOS. Remove it or, if the cask supports Linux, remove `depends_on :macos` or move a versioned macOS dependency to `on_macos`.
               x86_64_linux: "d"

        on_arm do
          depends_on macos: :monterey
        end
      end
    RUBY
  end

  it "reports unused `:no_check` checksums" do
    expect_offense <<~RUBY
      cask "foo" do
        on_macos do
          sha256 "a"
        end
        on_linux do
          sha256 :no_check
          ^^^^^^^^^^^^^^^^ Linux checksum in a cask that requires macOS. Remove it or, if the cask supports Linux, remove `depends_on :macos` or move a versioned macOS dependency to `on_macos`.
        end

        depends_on :macos
      end
    RUBY
  end

  it "only reports nested checksums for the architecture that requires macOS" do
    expect_offense <<~RUBY
      cask "foo" do
        on_arm do
          depends_on macos: :monterey
        end
        on_linux do
          on_arm do
            sha256 "a"
            ^^^^^^^^^^ Linux checksum in a cask that requires macOS. Remove it or, if the cask supports Linux, remove `depends_on :macos` or move a versioned macOS dependency to `on_macos`.
          end
          on_intel do
            sha256 "b"
          end
        end
      end
    RUBY
  end

  it "accepts a checksum in an `on_system` block that includes the required operating system" do
    expect_no_offenses <<~RUBY
      cask "foo" do
        on_system :linux, macos: :sonoma_or_older do
          sha256 "a"
        end

        depends_on :linux
      end
    RUBY
  end

  it "accepts a Linux checksum when only some languages require macOS" do
    expect_no_offenses <<~RUBY
      cask "foo" do
        sha256 arm:          "a",
               x86_64_linux: "b"

        language "en", default: true do
          "en"
        end
        language "zh" do
          depends_on macos: :monterey
          "zh"
        end
      end
    RUBY
  end

  it "accepts a Linux checksum for an architecture only supported on Linux" do
    expect_no_offenses <<~RUBY
      cask "foo" do
        sha256 arm:          "a",
               x86_64_linux: "b"

        on_arm do
          depends_on macos: :monterey
        end
        on_linux do
          depends_on arch: :x86_64
        end

        depends_on arch: :arm64
      end
    RUBY
  end

  it "accepts a Linux checksum shared with an architecture that supports Linux" do
    expect_no_offenses <<~RUBY
      cask "foo" do
        on_arm do
          depends_on macos: :monterey
        end
        on_linux do
          sha256 "a"
        end
      end
    RUBY
  end

  it "accepts a macOS dependency limited to an OS block" do
    expect_no_offenses <<~RUBY
      cask "foo" do
        sha256 arm:          "a",
               intel:        "b",
               arm64_linux:  "c",
               x86_64_linux: "d"

        on_macos do
          on_arm do
            depends_on macos: :monterey
          end
        end
      end
    RUBY
  end

  it "accepts checksums for the required operating system" do
    expect_no_offenses <<~RUBY
      cask "foo-macos" do
        sha256 arm:   "a",
               intel: "b"

        depends_on macos: :monterey
      end
      cask "foo-linux" do
        sha256 arm64_linux:  "a",
               x86_64_linux: "b"

        depends_on :linux
      end
      cask "foo-single" do
        sha256 "a"

        depends_on :linux
      end
    RUBY
  end

  it "accepts checksums for both operating systems without an OS dependency" do
    expect_no_offenses <<~RUBY
      cask "foo" do
        sha256 arm:          "a",
               x86_64_linux: "b"

        depends_on arch: :arm64
      end
    RUBY
  end
end
