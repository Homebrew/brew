# typed: strict
# frozen_string_literal: true

require "rubocops/rubocop-cask"

RSpec.describe RuboCop::Cop::Cask::StanzaOrder, :config do
  it "registers system conditionals after os stanzas" do
    expect(RuboCop::Cask::Constants::STANZA_GROUPS.take(2)).to eq([
      [:arch, :on_arch_conditional, :os, :on_system_conditional],
      [:version, :sha256],
    ])
  end

  it "registers every new top-level cask DSL" do
    stanzas = [
      :on_macos,
      :on_linux,
      :on_system_conditional,
      :app_image,
      :desktop_entry,
      :generated_script,
      :command_wrapper,
      :generate_completions_from_executable,
      :preflight_steps,
      :postflight_steps,
      :uninstall_preflight_steps,
      :uninstall_postflight_steps,
    ]
    expect(RuboCop::Cask::Constants::STANZA_ORDER).to include(*stanzas)
  end

  it "orders system conditionals before version and URL stanzas" do
    expect_offense <<~RUBY
      cask 'foo' do
        version :latest
        ^^^^^^^^^^^^^^^ `version` stanza out of order
        url 'https://foo.brew.sh/foo.zip'
        ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ `url` stanza out of order
        artifact = on_system_conditional macos: 'foo.dmg', linux: 'foo.AppImage'
        ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ `on_system_conditional` stanza out of order
      end
    RUBY

    expect_correction <<~RUBY
      cask 'foo' do
        artifact = on_system_conditional macos: 'foo.dmg', linux: 'foo.AppImage'
        version :latest
        url 'https://foo.brew.sh/foo.zip'
      end
    RUBY
  end

  it "accepts a sole stanza" do
    expect_no_offenses <<~RUBY
      cask 'foo' do
        version :latest
      end
    RUBY
  end

  it "accepts when all stanzas are in order" do
    expect_no_offenses <<~RUBY
      cask 'foo' do
        arch arm: "arm", intel: "x86_64"
        folder = on_arch_conditional arm: "darwin-arm64", intel: "darwin"
        version :latest
        sha256 :no_check
        foo = "bar"
      end
    RUBY
  end

  it "reports an offense when stanzas are out of order" do
    expect_offense <<~RUBY
      cask 'foo' do
        sha256 :no_check
        ^^^^^^^^^^^^^^^^ `sha256` stanza out of order
        version :latest
        ^^^^^^^^^^^^^^^ `version` stanza out of order
      end
    RUBY

    expect_correction <<~RUBY
      cask 'foo' do
        version :latest
        sha256 :no_check
      end
    RUBY
  end

  it "orders `app_image` after `app`" do
    expect_offense <<~RUBY
      cask 'foo' do
        app_image 'Foo.AppImage'
        ^^^^^^^^^^^^^^^^^^^^^^^^ `app_image` stanza out of order
        app 'Foo.app'
        ^^^^^^^^^^^^^ `app` stanza out of order
      end
    RUBY

    expect_correction <<~RUBY
      cask 'foo' do
        app 'Foo.app'
        app_image 'Foo.AppImage'
      end
    RUBY
  end

  it "orders `generated_script` before `installer`" do
    expect_offense <<~RUBY
      cask 'foo' do
        installer script: 'installer.sh'
        ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ `installer` stanza out of order
        generated_script 'installer.sh', content: '#!/bin/sh'
        ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ `generated_script` stanza out of order
      end
    RUBY

    expect_correction <<~RUBY
      cask 'foo' do
        generated_script 'installer.sh', content: '#!/bin/sh'
        installer script: 'installer.sh'
      end
    RUBY
  end

  it "orders `command_wrapper` after `binary`" do
    expect_offense <<~RUBY
      cask 'foo' do
        command_wrapper 'foo', executable: 'Foo.app/Contents/MacOS/foo'
        ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ `command_wrapper` stanza out of order
        binary 'foo'
        ^^^^^^^^^^^^ `binary` stanza out of order
      end
    RUBY

    expect_correction <<~RUBY
      cask 'foo' do
        binary 'foo'
        command_wrapper 'foo', executable: 'Foo.app/Contents/MacOS/foo'
      end
    RUBY
  end

  it "orders legacy flight blocks after matching install step blocks" do
    expect_offense <<~RUBY
      cask 'foo' do
        version :latest
        sha256 :no_check

        postflight do
        ^^^^^^^^^^^^^ `postflight` stanza out of order
          next
        end

        postflight_steps do
        ^^^^^^^^^^^^^^^^^^^ `postflight_steps` stanza out of order
          touch "foo"
        end
      end
    RUBY

    expect_correction <<~RUBY
      cask 'foo' do
        version :latest
        sha256 :no_check

        postflight_steps do
          touch "foo"
        end

        postflight do
          next
        end
      end
    RUBY
  end

  it "reports an offense when an `arch` stanza is out of order" do
    expect_offense <<~RUBY
      cask 'foo' do
        os macos: ">= :big_sur"
        ^^^^^^^^^^^^^^^^^^^^^^^ `os` stanza out of order
        version :latest
        ^^^^^^^^^^^^^^^ `version` stanza out of order
        sha256 :no_check
        ^^^^^^^^^^^^^^^^ `sha256` stanza out of order
        arch arm: "arm", intel: "x86_64"
        ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ `arch` stanza out of order
      end
    RUBY

    expect_correction <<~RUBY
      cask 'foo' do
        arch arm: "arm", intel: "x86_64"
        os macos: ">= :big_sur"
        version :latest
        sha256 :no_check
      end
    RUBY
  end

  it "reports an offense when an `on_arch_conditional` variable assignment is out of order" do
    expect_offense <<~RUBY
      cask 'foo' do
        arch arm: "arm", intel: "x86_64"
        sha256 :no_check
        ^^^^^^^^^^^^^^^^ `sha256` stanza out of order
        version :latest
        folder = on_arch_conditional arm: "darwin-arm64", intel: "darwin"
        ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ `on_arch_conditional` stanza out of order
      end
    RUBY

    expect_correction <<~RUBY
      cask 'foo' do
        arch arm: "arm", intel: "x86_64"
        folder = on_arch_conditional arm: "darwin-arm64", intel: "darwin"
        version :latest
        sha256 :no_check
      end
    RUBY
  end

  it "reports an offense when an `on_arch_conditional` variable assignment is above an `arch` stanza" do
    expect_offense <<~RUBY
      cask 'foo' do
        folder = on_arch_conditional arm: "darwin-arm64", intel: "darwin"
        ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ `on_arch_conditional` stanza out of order
        arch arm: "arm", intel: "x86_64"
        ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ `arch` stanza out of order
        version :latest
        sha256 :no_check
      end
    RUBY

    expect_correction <<~RUBY
      cask 'foo' do
        arch arm: "arm", intel: "x86_64"
        folder = on_arch_conditional arm: "darwin-arm64", intel: "darwin"
        version :latest
        sha256 :no_check
      end
    RUBY
  end

  it "reports an offense when multiple stanzas are out of order" do
    expect_offense <<~RUBY
      cask 'foo' do
        url 'https://foo.brew.sh/foo.zip'
        ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ `url` stanza out of order
        uninstall :quit => 'com.example.foo',
        ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ `uninstall` stanza out of order
                  :kext => 'com.example.foo.kext'
        version :latest
        ^^^^^^^^^^^^^^^ `version` stanza out of order
        app 'Foo.app'
        sha256 :no_check
        ^^^^^^^^^^^^^^^^ `sha256` stanza out of order
      end
    RUBY

    expect_correction <<~RUBY
      cask 'foo' do
        version :latest
        sha256 :no_check
        url 'https://foo.brew.sh/foo.zip'
        app 'Foo.app'
        uninstall :quit => 'com.example.foo',
                  :kext => 'com.example.foo.kext'
      end
    RUBY
  end

  it "does not reorder multiple stanzas of the same type" do
    expect_offense <<~RUBY
      cask 'foo' do
        name 'Foo'
        ^^^^^^^^^^ `name` stanza out of order
        url 'https://foo.brew.sh/foo.zip'
        ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ `url` stanza out of order
        name 'FancyFoo'
        ^^^^^^^^^^^^^^^ `name` stanza out of order
        version :latest
        ^^^^^^^^^^^^^^^ `version` stanza out of order
        app 'Foo.app'
        ^^^^^^^^^^^^^ `app` stanza out of order
        sha256 :no_check
        ^^^^^^^^^^^^^^^^ `sha256` stanza out of order
        name 'FunkyFoo'
        ^^^^^^^^^^^^^^^ `name` stanza out of order
      end
    RUBY

    expect_correction <<~RUBY
      cask 'foo' do
        version :latest
        sha256 :no_check
        url 'https://foo.brew.sh/foo.zip'
        name 'Foo'
        name 'FancyFoo'
        name 'FunkyFoo'
        app 'Foo.app'
      end
    RUBY
  end

  it "alphabetizes `depends_on` stanzas" do
    expect_offense <<~RUBY
      cask "foo" do
        depends_on macos: :ventura
        ^^^^^^^^^^^^^^^^^^^^^^^^^^ `depends_on` stanza out of order
        depends_on arch: :arm64
        ^^^^^^^^^^^^^^^^^^^^^^^ `depends_on` stanza out of order
      end
    RUBY

    expect_correction <<~RUBY
      cask "foo" do
        depends_on arch: :arm64
        depends_on macos: :ventura
      end
    RUBY
  end

  it "alphabetizes `depends_on` stanzas with the same key by value" do
    expect_offense <<~RUBY
      cask "foo" do
        depends_on formula: "zlib"
        ^^^^^^^^^^^^^^^^^^^^^^^^^^ `depends_on` stanza out of order
        depends_on formula: "foo"
        ^^^^^^^^^^^^^^^^^^^^^^^^^ `depends_on` stanza out of order
      end
    RUBY

    expect_correction <<~RUBY
      cask "foo" do
        depends_on formula: "foo"
        depends_on formula: "zlib"
      end
    RUBY
  end

  it "alphabetizes scalar and array-valued `depends_on` stanzas by value" do
    expect_offense <<~RUBY
      cask "foo" do
        depends_on formula: "zebra"
        ^^^^^^^^^^^^^^^^^^^^^^^^^^^ `depends_on` stanza out of order
        depends_on formula: ["alpha"]
        ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ `depends_on` stanza out of order
      end
    RUBY

    expect_correction <<~RUBY
      cask "foo" do
        depends_on formula: ["alpha"]
        depends_on formula: "zebra"
      end
    RUBY
  end

  it "does not sort `depends_on` stanzas that reference local variables" do
    expect_no_offenses <<~RUBY
      cask "foo" do
        depends_on macos: :ventura
        formula_name = "foo"
        depends_on formula: formula_name
      end
    RUBY
  end

  it "alphabetizes `depends_on` stanzas inside an OS block" do
    expect_offense <<~RUBY
      cask "foo" do
        on_macos do
          depends_on macos: :ventura
          ^^^^^^^^^^^^^^^^^^^^^^^^^^ `depends_on` stanza out of order
          depends_on arch: :arm64
          ^^^^^^^^^^^^^^^^^^^^^^^ `depends_on` stanza out of order
        end
      end
    RUBY

    expect_correction <<~RUBY
      cask "foo" do
        on_macos do
          depends_on arch: :arm64
          depends_on macos: :ventura
        end
      end
    RUBY
  end

  it "keeps comments with alphabetized `depends_on` stanzas" do
    expect_offense <<~RUBY
      cask "foo" do
        # macOS requirement
        depends_on macos: :ventura
        ^^^^^^^^^^^^^^^^^^^^^^^^^^ `depends_on` stanza out of order
        # architecture requirement
        depends_on arch: :arm64
        ^^^^^^^^^^^^^^^^^^^^^^^ `depends_on` stanza out of order
      end
    RUBY

    expect_correction <<~RUBY
      cask "foo" do
        # architecture requirement
        depends_on arch: :arm64
        # macOS requirement
        depends_on macos: :ventura
      end
    RUBY
  end

  it "alphabetizes parenthesized `depends_on` stanzas" do
    expect_offense <<~RUBY
      cask "foo" do
        depends_on(macos: :ventura)
        ^^^^^^^^^^^^^^^^^^^^^^^^^^^ `depends_on` stanza out of order
        depends_on(arch: :arm64)
        ^^^^^^^^^^^^^^^^^^^^^^^^ `depends_on` stanza out of order
      end
    RUBY

    expect_correction <<~RUBY
      cask "foo" do
        depends_on(arch: :arm64)
        depends_on(macos: :ventura)
      end
    RUBY
  end

  it "alphabetizes mixed parenthesized and bare `depends_on` stanzas" do
    expect_offense <<~RUBY
      cask "foo" do
        depends_on(macos: :ventura)
        ^^^^^^^^^^^^^^^^^^^^^^^^^^^ `depends_on` stanza out of order
        depends_on formula: "foo"
        ^^^^^^^^^^^^^^^^^^^^^^^^^ `depends_on` stanza out of order
      end
    RUBY

    expect_correction <<~RUBY
      cask "foo" do
        depends_on formula: "foo"
        depends_on(macos: :ventura)
      end
    RUBY
  end

  it "keeps associated comments when auto-correcting" do
    expect_offense <<~RUBY
      cask 'foo' do
        version :latest
        # comment with an empty line between

        # comment directly above
        postflight do
        ^^^^^^^^^^^^^ `postflight` stanza out of order
          puts 'We have liftoff!'
        end
        sha256 :no_check # comment on same line
        ^^^^^^^^^^^^^^^^ `sha256` stanza out of order
      end
    RUBY

    expect_correction <<~RUBY, loop: false
      cask 'foo' do
        version :latest
        sha256 :no_check # comment on same line
        # comment with an empty line between

        # comment directly above
        postflight do
          puts 'We have liftoff!'
        end
      end
    RUBY
  end

  it "reports an offense when an `on_arch_conditional` variable assignment with a comment is out of order" do
    expect_offense <<~RUBY
      cask 'foo' do
        version :latest
        ^^^^^^^^^^^^^^^ `version` stanza out of order
        sha256 :no_check
        ^^^^^^^^^^^^^^^^ `sha256` stanza out of order
        # comment with an empty line between

        # comment directly above
        postflight do
        ^^^^^^^^^^^^^ `postflight` stanza out of order
          puts 'We have liftoff!'
        end
        folder = on_arch_conditional arm: "darwin-arm64", intel: "darwin" # comment on same line
        ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ `on_arch_conditional` stanza out of order
      end
    RUBY

    expect_correction <<~RUBY
      cask 'foo' do
        folder = on_arch_conditional arm: "darwin-arm64", intel: "darwin" # comment on same line
        version :latest
        sha256 :no_check
        # comment with an empty line between

        # comment directly above
        postflight do
          puts 'We have liftoff!'
        end
      end
    RUBY
  end

  shared_examples "caveats" do |caveats|
    it "reports an offense when a `caveats` stanza is out of order" do
      # Indent all except the first line.
      interpolated_caveats = caveats.lines.map { |l| "  #{l}" }.join.strip

      expect_offense <<~RUBY
        cask 'foo' do
          name 'Foo'
          ^^^^^^^^^^ `name` stanza out of order
          url 'https://foo.brew.sh/foo.zip'
          ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ `url` stanza out of order
          #{interpolated_caveats}
          version :latest
          ^^^^^^^^^^^^^^^ `version` stanza out of order
          app 'Foo.app'
          sha256 :no_check
          ^^^^^^^^^^^^^^^^ `sha256` stanza out of order
        end
      RUBY

      # Remove offense annotations.
      corrected_caveats = interpolated_caveats.gsub(/\n\s*\^+\s+.*$/, "")

      expect_correction <<~RUBY
        cask 'foo' do
          version :latest
          sha256 :no_check
          url 'https://foo.brew.sh/foo.zip'
          name 'Foo'
          app 'Foo.app'
          #{corrected_caveats}
        end
      RUBY
    end
  end

  context "when caveats is a one-line string" do
    include_examples "caveats", <<~CAVEATS
      caveats 'This is a one-line caveat.'
      ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ `caveats` stanza out of order
    CAVEATS
  end

  context "when caveats is a heredoc" do
    include_examples "caveats", <<~CAVEATS
      caveats <<~EOS
      ^^^^^^^^^^^^^^ `caveats` stanza out of order
        This is a multiline caveat.

        Let's hope it doesn't cause any problems!
      EOS
    CAVEATS
  end

  context "when caveats is a block" do
    include_examples "caveats", <<~CAVEATS
      caveats do
      ^^^^^^^^^^ `caveats` stanza out of order
        puts 'This is a multiline caveat.'

        puts "Let's hope it doesn't cause any problems!"
      end
    CAVEATS
  end

  it "reports an offense when the `postflight` stanza is out of order" do
    expect_offense <<~RUBY
      cask 'foo' do
        name 'Foo'
        ^^^^^^^^^^ `name` stanza out of order
        url 'https://foo.brew.sh/foo.zip'
        ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ `url` stanza out of order
        postflight do
        ^^^^^^^^^^^^^ `postflight` stanza out of order
          puts 'We have liftoff!'
        end
        version :latest
        ^^^^^^^^^^^^^^^ `version` stanza out of order
        app 'Foo.app'
        sha256 :no_check
        ^^^^^^^^^^^^^^^^ `sha256` stanza out of order
      end
    RUBY

    expect_correction <<~RUBY
      cask 'foo' do
        version :latest
        sha256 :no_check
        url 'https://foo.brew.sh/foo.zip'
        name 'Foo'
        app 'Foo.app'
        postflight do
          puts 'We have liftoff!'
        end
      end
    RUBY
  end

  it "supports `on_arch` blocks and their contents" do
    expect_offense <<~RUBY
      cask 'foo' do
        on_intel do
        ^^^^^^^^^^^ `on_intel` stanza out of order
          url "https://foo.brew.sh/foo-intel.zip"
          ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ `url` stanza out of order

          version :latest
          ^^^^^^^^^^^^^^^ `version` stanza out of order
          sha256 :no_check
          ^^^^^^^^^^^^^^^^ `sha256` stanza out of order
        end
        on_arm do
        ^^^^^^^^^ `on_arm` stanza out of order
          version :latest
          sha256 :no_check

          url "https://foo.brew.sh/foo-arm.zip"
        end
      end
    RUBY

    expect_correction <<~RUBY
      cask 'foo' do
        on_arm do
          version :latest
          sha256 :no_check

          url "https://foo.brew.sh/foo-arm.zip"
        end
        on_intel do
          version :latest

          sha256 :no_check
          url "https://foo.brew.sh/foo-intel.zip"
        end
      end
    RUBY
  end

  it "registers an offense when `on_os` stanzas and their contents are out of order" do
    expect_offense <<~RUBY
      cask "foo" do
        on_ventura do
        ^^^^^^^^^^^^^ `on_ventura` stanza out of order
          sha256 "abc123"
          ^^^^^^^^^^^^^^^ `sha256` stanza out of order
          version :latest
          ^^^^^^^^^^^^^^^ `version` stanza out of order
          url "https://foo.brew.sh/foo-ventura.zip"
        end
        on_monterey do
          sha256 "def456"
          ^^^^^^^^^^^^^^^ `sha256` stanza out of order
          version "0.7"
          ^^^^^^^^^^^^^ `version` stanza out of order
          url "https://foo.brew.sh/foo-monterey.zip"
        end
        on_sequoia do
        ^^^^^^^^^^^^^ `on_sequoia` stanza out of order
          version :latest
          sha256 "ghi789"
          url "https://foo.brew.sh/foo-sequoia.zip"
        end
        on_big_sur do
        ^^^^^^^^^^^^^ `on_big_sur` stanza out of order
          sha256 "jkl012"
          ^^^^^^^^^^^^^^^ `sha256` stanza out of order
          version :latest
          ^^^^^^^^^^^^^^^ `version` stanza out of order

          url "https://foo.brew.sh/foo-big-sur.zip"
        end
      end
    RUBY

    expect_correction <<~RUBY
      cask "foo" do
        on_big_sur do
          version :latest
          sha256 "jkl012"

          url "https://foo.brew.sh/foo-big-sur.zip"
        end
        on_monterey do
          version "0.7"
          sha256 "def456"
          url "https://foo.brew.sh/foo-monterey.zip"
        end
        on_ventura do
          version :latest
          sha256 "abc123"
          url "https://foo.brew.sh/foo-ventura.zip"
        end
        on_sequoia do
          version :latest
          sha256 "ghi789"
          url "https://foo.brew.sh/foo-sequoia.zip"
        end
      end
    RUBY
  end
end
