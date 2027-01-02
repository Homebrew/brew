# typed: strict
# frozen_string_literal: true

require "diagnostic"
require "system_command"

RSpec.describe "shims/as-brew-user/brew", type: :system do
  sig { returns(Pathname) }
  let(:shim) { HOMEBREW_SHIMS_PATH/"as-brew-user/brew" }

  before do
    prefix = mktmpdir
    brew = prefix/"bin/brew"
    brew.dirname.mkpath
    brew.write <<~SH
      #!/bin/bash
      printf '%s\\n' "$PWD" "$@"
      echo "$HOMEBREW_NO_AUTO_UPDATE" >&2
      exit 42
    SH
    brew.chmod(0755)
    ENV["HOMEBREW_PREFIX"] = prefix.to_s
  end

  it "delegates package management outside a private home and preserves the exit status" do
    ENV["HOME"] = Dir.pwd
    result = SystemCommand.run(shim, args: ["install", "--formula", "wget"])

    expect([result.stdout.lines(chomp: true), result.status.exitstatus])
      .to eq([%w[/ as-brew-user install --formula wget], 42])
  end

  it "keeps relative paths and argument boundaries for local packages and Brewfiles" do
    ENV["HOME"] = Dir.pwd
    [%w[install ./formula.rb], ["bundle", "upgrade", "--file", "./My Brewfile"]].each do |args|
      expect(SystemCommand.run(shim, args:).stdout.lines(chomp: true)).to eq([Dir.pwd, "as-brew-user", *args])
    end
  end

  it "keeps shell setup, user commands and explicit switches with the caller" do
    [
      %w[shellenv zsh], %w[--prefix], %w[tap], %w[services list], %w[as-brew-user update],
      %w[exec id], %w[bundle exec id], %w[install --help]
    ].each do |args|
      expect(SystemCommand.run(shim, args:).stdout.lines(chomp: true)).to eq([Dir.pwd, *args])
    end
  end

  it "runs Bundle as the owner when it installs dependencies before a subcommand" do
    ENV.delete("HOMEBREW_NO_AUTO_UPDATE")
    [%w[bundle check --install], %w[bundle --install check], %w[bundle list --install]].each do |args|
      result = SystemCommand.run(shim, args:)

      expect([result.stdout.lines(chomp: true), result.stderr]).to eq([[Dir.pwd, "as-brew-user", *args], "\n"])
    end
  end

  it "keeps plain checks and options passed through bundle exec with the caller" do
    ENV.delete("HOMEBREW_NO_AUTO_UPDATE")
    [%w[bundle check], %w[bundle --file=Brewfile exec id], %w[bundle exec -- tool --install]].each do |args|
      result = SystemCommand.run(shim, args:)

      expect([result.stdout.lines(chomp: true), result.stderr]).to eq([[Dir.pwd, *args], "1\n"])
    end
  end

  it "passes a leading verbose flag to the delegated command" do
    expect(SystemCommand.run(shim, args: %w[-v upgrade]).stdout.lines.drop(1).map(&:chomp))
      .to eq(%w[as-brew-user upgrade -v])
  end

  it "routes the documented alias through the shim" do
    ENV["HOMEBREW_REPOSITORY"] = HOMEBREW_LIBRARY_PATH.parent.parent.to_s
    script = <<~SH
      alias brew='"$HOMEBREW_REPOSITORY/Library/Homebrew/shims/as-brew-user/brew"'
      brew services list
    SH
    result = SystemCommand.run("/bin/bash", args: ["-O", "expand_aliases", "-c", script])

    expect(result.stdout.lines(chomp: true)).to eq([Dir.pwd, "services", "list"])
  end

  it "delegates changes to receipts, versioned formulae and Homebrew's Ruby" do
    [%w[tab --installed-on-request wget], %w[version-install wget 1.25.0], %w[setup-ruby],
     %w[vendor-install ruby]].each do |args|
      expect(SystemCommand.run(shim, args:).stdout.lines.drop(1).map(&:chomp)).to eq(["as-brew-user", *args])
    end
  end

  it "recognises the shipped shim in PATH" do
    checks = Homebrew::Diagnostic::Checks.new
    allow(checks).to receive(:paths).and_return([shim.dirname.to_s])
    expect(checks.check_brew_path).to be_nil
  end
end
