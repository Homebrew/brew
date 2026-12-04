# typed: strict
# frozen_string_literal: true

require "rubocops/rubocop-cask"

RSpec.describe RuboCop::Cop::Cask::ArrayAlphabetization, :config do
  it "reports an offense when a single `zap trash` path is specified in an array" do
    expect_offense(<<~CASK)
      cask "foo" do
        url "https://example.com/foo.zip"

        zap trash: ["~/Library/Application Support/Foo"]
                   ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ Avoid single-element arrays by removing the []
      end
    CASK

    expect_correction(<<~CASK)
      cask "foo" do
        url "https://example.com/foo.zip"

        zap trash: "~/Library/Application Support/Foo"
      end
    CASK
  end

  it "puts each element of a single-line array on its own line and sorts them" do
    expect_offense(<<~CASK)
      cask "foo" do
        url "https://example.com/foo.zip"

        uninstall launchctl: ["com.example.foo.helper", "com.example.foo.agent"],
                             ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ Put each array element on its own line
                  quit:      ["com.example.foo", "com.example.bar"]
                             ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ Put each array element on its own line
      end
    CASK

    expect_correction(<<~CASK)
      cask "foo" do
        url "https://example.com/foo.zip"

        uninstall launchctl: [
                    "com.example.foo.agent",
                    "com.example.foo.helper",
                  ],
                  quit:      [
                    "com.example.bar",
                    "com.example.foo",
                  ]
      end
    CASK
  end

  it "puts each element of a single-line percent literal array on its own line" do
    expect_offense(<<~CASK)
      cask "foo" do
        url "https://example.com/foo.zip"

        conflicts_with cask: %w[foo-beta foo-nightly]
                             ^^^^^^^^^^^^^^^^^^^^^^^^ Put each array element on its own line
      end
    CASK

    expect_correction(<<~CASK)
      cask "foo" do
        url "https://example.com/foo.zip"

        conflicts_with cask: %w[
          foo-beta
          foo-nightly
        ]
      end
    CASK
  end

  it "allows single-line arrays in `uninstall signal`" do
    expect_no_offenses(<<~CASK)
      cask "foo" do
        url "https://example.com/foo.zip"

        uninstall signal: ["TERM", "com.example.foo"]
      end
    CASK
  end

  it "reports an offense when the `zap` stanza paths are not in alphabetical order" do
    expect_offense(<<~CASK)
      cask "foo" do
        url "https://example.com/foo.zip"

        zap trash: [
                   ^ The array elements should be ordered alphabetically
          "/Library/Application Support/Foo",
          "/Library/Application Support/Baz",
          "~/Library/Application Support/Foo",
          "~/.dotfiles/thing",
          "~/Library/Application Support/Bar",
        ],
        rmdir: [
               ^ The array elements should be ordered alphabetically
          "/Applications/foo/nested/blah",
          "/Applications/foo/",
        ]
      end
    CASK

    expect_correction(<<~CASK)
      cask "foo" do
        url "https://example.com/foo.zip"

        zap trash: [
          "/Library/Application Support/Baz",
          "/Library/Application Support/Foo",
          "~/.dotfiles/thing",
          "~/Library/Application Support/Bar",
          "~/Library/Application Support/Foo",
        ],
        rmdir: [
          "/Applications/foo/",
          "/Applications/foo/nested/blah",
        ]
      end
    CASK
  end

  it "sorts by element content regardless of inconsistent indentation" do
    expect_offense(<<~CASK)
      cask "foo" do
        url "https://example.com/foo.zip"

        zap trash: [
                   ^ The array elements should be ordered alphabetically
             "~/Library/Caches/Foo",
             "~/Library/HTTPStorages/Foo",
          "~/Library/Application Support/Foo",
        ]
      end
    CASK

    expect_correction(<<~CASK)
      cask "foo" do
        url "https://example.com/foo.zip"

        zap trash: [
          "~/Library/Application Support/Foo",
             "~/Library/Caches/Foo",
             "~/Library/HTTPStorages/Foo",
        ]
      end
    CASK
  end

  it "autocorrects alphabetization in zap trash paths with interpolation" do
    expect_offense(<<~CASK)
      cask "foo" do
        url "https://example.com/foo.zip"

        zap trash: [
                   ^ The array elements should be ordered alphabetically
          "~/Library/Application Support/Foo",
          "~/Library/Application Support/Bar\#{version.major}",
        ]
      end
    CASK

    expect_correction(<<~CASK)
      cask "foo" do
        url "https://example.com/foo.zip"

        zap trash: [
          "~/Library/Application Support/Bar\#{version.major}",
          "~/Library/Application Support/Foo",
        ]
      end
    CASK
  end

  it "reports an offense when a single cask is specified in an array" do
    expect_offense(<<~CASK)
      cask "foo" do
        url "https://example.com/foo.zip"

        conflicts_with cask: ["bar"]
                             ^^^^^^^ Avoid single-element arrays by removing the []
      end
    CASK

    expect_correction(<<~CASK)
      cask "foo" do
        url "https://example.com/foo.zip"

        conflicts_with cask: "bar"
      end
    CASK
  end

  it "reports an offense when a single cask is specified in a multi-line array" do
    expect_offense(<<~CASK)
      cask "foo" do
        url "https://example.com/foo.zip"

        conflicts_with cask: [
                             ^ Avoid single-element arrays by removing the []
          "bar"
        ]
      end
    CASK

    expect_correction(<<~CASK)
      cask "foo" do
        url "https://example.com/foo.zip"

        conflicts_with cask: "bar"
      end
    CASK
  end

  it "autocorrects alphabetization in `conflicts_with` methods" do
    expect_offense(<<~CASK)
      cask "foo" do
        url "https://example.com/foo.zip"

        conflicts_with cask: [
                             ^ The array elements should be ordered alphabetically
          "something",
          "other",
        ]
      end
    CASK

    expect_correction(<<~CASK)
      cask "foo" do
        url "https://example.com/foo.zip"

        conflicts_with cask: [
          "other",
          "something",
        ]
      end
    CASK
  end

  it "autocorrects alphabetization in `uninstall` methods" do
    expect_offense(<<~CASK)
      cask "foo" do
        url "https://example.com/foo.zip"

        uninstall pkgutil: [
                           ^ The array elements should be ordered alphabetically
          "something",
          "other",
        ],
        script: [
          "ordered",
          "differently",
        ]
      end
    CASK

    expect_correction(<<~CASK)
      cask "foo" do
        url "https://example.com/foo.zip"

        uninstall pkgutil: [
          "other",
          "something",
        ],
        script: [
          "ordered",
          "differently",
        ]
      end
    CASK
  end

  it "ignores `uninstall` methods with commands" do
    expect_no_offenses(<<~CASK)
      cask "foo" do
        url "https://example.com/foo.zip"

        uninstall script: {
          args: ["--mode=something", "--another-mode"],
          executable: "thing",
        }
      end
    CASK
  end

  it "moves comments when autocorrecting" do
    expect_offense(<<~CASK)
      cask "foo" do
        url "https://example.com/foo.zip"

        zap trash: [
                   ^ The array elements should be ordered alphabetically
          # comment related to foo
          "~/Library/Application Support/Foo",
          # a really long comment related to Zoo
          # and the Zoo comment continues
          "~/Library/Application Support/Zoo",
          "~/Library/Application Support/Bar",
          "~/Library/Application Support/Baz", # in-line comment
        ]
      end
    CASK

    expect_correction(<<~CASK)
      cask "foo" do
        url "https://example.com/foo.zip"

        zap trash: [
          "~/Library/Application Support/Bar",
          "~/Library/Application Support/Baz", # in-line comment
          # comment related to foo
          "~/Library/Application Support/Foo",
          # a really long comment related to Zoo
          # and the Zoo comment continues
          "~/Library/Application Support/Zoo",
        ]
      end
    CASK
  end
end
