# typed: strict
# frozen_string_literal: true

RSpec.describe "startup/config.rb", :integration_test, type: :system do
  sig { returns(Pathname) }
  let(:root) { mktmpdir }

  # Loads the real configuration, rather than the test suite's, in a process of its own.
  sig { params(env: T::Hash[String, T.nilable(String)]).returns([String, String, Process::Status]) }
  def load_config(env = {})
    ruby_script(TEST_FIXTURE_DIR/"scripts/startup_config.rb", env: {
      "HOME"                          => (root/"home").to_s,
      "HOMEBREW_BREW_FILE"            => (root/"bin/brew").to_s,
      "HOMEBREW_PREFIX"               => root.to_s,
      "HOMEBREW_CELLAR"               => (root/"Cellar").to_s,
      "HOMEBREW_CACHE"                => (root/"cache").to_s,
      "HOMEBREW_TEMP"                 => (root/"temp").to_s,
      "HOMEBREW_REPOSITORY"           => (root/"repository").to_s,
      "HOMEBREW_LIBRARY"              => (root/"repository/Library").to_s,
      "HOMEBREW_CASKROOM"             => (root/"Caskroom").to_s,
      "HOMEBREW_LOGS"                 => "~/Library/Logs/Homebrew",
      "HOMEBREW_RUBY_WARNINGS"        => "-W1",
      "HOMEBREW_RUBY_DISABLE_OPTIONS" => "--disable=gems,rubyopt",
      **env,
    })
  end

  sig { params(env: T::Hash[String, T.nilable(String)]).returns(T::Hash[String, T.untyped]) }
  def config(env = {})
    JSON.parse(load_config(env).first)
  end

  it "defines Homebrew's paths and Ruby arguments from the environment" do
    expect(config).to include(
      "HOMEBREW_BREW_FILE"      => (root/"bin/brew").to_s,
      "HOMEBREW_CELLAR"         => (root/"Cellar").to_s,
      "HOMEBREW_CASKROOM"       => (root/"Caskroom").to_s,
      "HOMEBREW_REPOSITORY"     => (root/"repository").to_s,
      "HOMEBREW_SHIMS_PATH"     => (root/"repository/Library/Homebrew/shims").to_s,
      "HOMEBREW_TAP_DIRECTORY"  => (root/"repository/Library/Taps").to_s,
      "HOMEBREW_LOCKS"          => (root/"var/homebrew/locks").to_s,
      "HOMEBREW_CACHE_FORMULA"  => (root/"cache/Formula").to_s,
      "HOMEBREW_LOGS"           => (root/"home/Library/Logs/Homebrew").to_s,
      "HOMEBREW_ALIASES"        => (root/"home/.brew-aliases").to_s,
      "HOMEBREW_RUBY_EXEC_ARGS" => [RUBY_PATH.to_s, "-W1", "--disable=gems,rubyopt"],
    )
  end

  it "creates a missing temporary directory and resolves symlinks to it" do
    (root/"real").mkpath
    (root/"link").make_symlink(root/"real")

    expect([config("HOMEBREW_TEMP" => (root/"link/temp").to_s).fetch("HOMEBREW_TEMP"),
            (root/"real/temp").directory?])
      .to eq([(root/"real/temp").to_s, true])
  end

  it "resolves an existing aliases directory" do
    (root/"aliases").mkpath
    (root/"home/.config").mkpath
    (root/"home/.config/brew-aliases").make_symlink(root/"aliases")

    expect(config.fetch("HOMEBREW_ALIASES")).to eq((root/"aliases").to_s)
  end

  it "refuses to load when `brew` was not run through `bin/brew`" do
    _, stderr, status = load_config("HOMEBREW_BREW_FILE" => nil)

    expect([status.success?, stderr])
      .to match([false, %r{HOMEBREW_BREW_FILE was not exported! Please call bin/brew directly! \(RuntimeError\)}])
  end
end
