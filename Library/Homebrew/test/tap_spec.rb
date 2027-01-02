# typed: true
# frozen_string_literal: true

require "securerandom"
require "utils/output"

RSpec.describe Tap do
  sig { returns(Tap) }
  subject(:homebrew_foo_tap) { described_class.fetch("Homebrew", "foo") }

  sig { returns(Pathname) }
  def path = HOMEBREW_TAP_DIRECTORY/"homebrew/homebrew-foo"
  def formula_file = path/"Formula/foo.rb"
  def alias_file = path/"Aliases/bar"
  let(:cmd_file) { path/"cmd/brew-tap-cmd.rb" }

  include FileUtils

  alias_matcher :have_cask_file, :be_cask_file
  alias_matcher :have_formula_file, :be_formula_file
  alias_matcher :have_custom_remote, :be_custom_remote

  before do
    path.mkpath
    (path/"audit_exceptions").mkpath
    (path/"style_exceptions").mkpath

    # requiring utils/output in tap.rb should be enough but it's not for no apparent reason.
    $stderr.extend(Utils::Output::Mixin)
  end

  it "does not grant completion trust to a custom core checkout in API mode" do
    tap = CoreTap.instance
    allow(tap.git_repository).to receive(:origin_url).and_return("https://git.example.com/other/core")
    allow(Homebrew::EnvConfig).to receive(:no_install_from_api?).and_return(false)

    expect(tap.official_git_checkout?).to be(false)
  end

  it "does not read the origin of a third-party tap" do
    tap = described_class.fetch("someone", "foo")
    allow(tap.git_repository).to receive(:origin_url).and_raise("origin must not be read")

    expect(tap.official_git_checkout?).to be(false)
  end

  def setup_tap_files
    formula_file.dirname.mkpath
    formula_file.write <<~RUBY
      class Foo < Formula
        url "https://brew.sh/foo-1.0.tar.gz"
      end
    RUBY

    alias_file.parent.mkpath
    ln_s formula_file, alias_file

    (path/"formula_renames.json").write <<~JSON
      { "oldname": "foo" }
    JSON

    (path/"tap_migrations.json").write <<~JSON
      { "removed-formula": "homebrew/foo" }
    JSON

    %w[audit_exceptions style_exceptions].each do |exceptions_directory|
      (path/exceptions_directory).mkpath

      (path/"#{exceptions_directory}/formula_list.json").write <<~JSON
        [ "foo", "bar" ]
      JSON

      (path/"#{exceptions_directory}/formula_hash.json").write <<~JSON
        { "foo": "foo1", "bar": "bar1" }
      JSON
    end

    [
      cmd_file,
      path/"manpages/brew-tap-cmd.1",
      path/"completions/bash/brew-tap-cmd",
      path/"completions/zsh/_brew-tap-cmd",
      path/"completions/fish/brew-tap-cmd.fish",
    ].each do |f|
      f.parent.mkpath
      touch f
    end

    chmod 0755, cmd_file
  end

  def setup_git_repo
    path.cd do
      system "git", "init"
      system "git", "remote", "add", "origin", "https://github.com/Homebrew/homebrew-foo"
      system "git", "add", "--all"
      system "git", "commit", "-m", "init"
    end
  end

  # `Tap` calls `ohai` on `$stderr`, which the stream RSpec captures output with lacks.
  def with_stderr_ohai
    $stderr.extend(Utils::Output::Mixin)
    yield
  end

  def setup_completion(link:)
    allow(Commands).to receive(:rebuild_commands_completion_list)
    allow(CacheStoreDatabase).to receive(:use).and_call_original
    allow(CacheStoreDatabase).to receive(:use).with(:descriptions)
    allow(CacheStoreDatabase).to receive(:use).with(:cask_descriptions)

    HOMEBREW_REPOSITORY.cd do
      system "git", "init"
      system "git", "config", "--replace-all", "homebrew.linkcompletions", link.to_s
      system "git", "config", "--replace-all", "homebrew.completionsmessageshown", "true"
    end
  end

  describe "::fetch" do
    it "recognises both core tap names", :aggregate_failures do
      expect(described_class.fetch("Homebrew", "core")).to be_a(CoreTap)
      expect(described_class.fetch("Homebrew", "homebrew")).to be_a(CoreTap)
    end

    it "normalises the tap name", :aggregate_failures do
      tap = described_class.fetch("Homebrew", "foo")
      expect(tap).to be_a(described_class)
      expect(tap.name).to eq("homebrew/foo")
    end

    it "rejects a name without a repository" do
      expect { described_class.fetch("foo") }.to raise_error(Tap::InvalidNameError, /Invalid tap name/)
    end

    it "rejects extra path components", :aggregate_failures do
      expect { described_class.fetch("homebrew/homebrew/bar") }
        .to raise_error(Tap::InvalidNameError, /Invalid tap name/)
      expect { described_class.fetch("homebrew", "homebrew/baz") }
        .to raise_error(Tap::InvalidNameError, /Invalid tap name/)
    end

    it "rejects paths" do
      ["../foo", "./foo", "/foo"].each do |name|
        expect { described_class.fetch(name) }.to raise_error(Tap::InvalidNameError, /Invalid tap name/)
      end
    end
  end

  specify "::fetch raises an error `brew.rb` prints without a backtrace" do
    expect { described_class.fetch("foo") }.to raise_error(RuntimeError, /Invalid tap name/)
  end

  describe "::from_path" do
    let(:tap) { described_class.fetch("Homebrew", "core") }
    let(:path) { tap.path }

    it "returns the Tap for a Formula path" do
      expect(described_class.from_path(path/"Formula/formula.rb")).to eq tap
    end

    it "returns the Tap when given its exact path" do
      expect(described_class.from_path(path)).to eq tap
    end

    test_each ["Formula/f\no/formula.rb", "Formula/f\r\no/formula.rb", "Casks/ca\nsk.rb",
               "cmd/brew-fo\no.rb"] do |file|
      it "returns the Tap for a path containing newlines: #{file.inspect}" do
        expect(described_class.from_path(path/file)).to eq tap
      end
    end

    context "when a newline precedes another tap's path" do
      let(:tap) { described_class.fetch("thirdparty", "foo") }

      after do
        tap.uninstall
      end

      it "returns the original Tap" do
        expect(described_class.from_path(path/"Formula/a\n#{CoreTap.instance.path}/Formula/foo.rb")).to eq tap
      end
    end

    context "when path contains a dot" do
      let(:tap) { described_class.fetch("str4d.xyz", "rage") }

      after do
        tap.uninstall
      end

      it "returns the Tap when given its exact path" do
        expect(described_class.from_path(path)).to eq tap
      end
    end
  end

  describe "::allowed_taps" do
    before { allow(Homebrew::EnvConfig).to receive(:allowed_taps).and_return("homebrew/allowed") }

    it "returns the references from the environment" do
      expect(described_class.allowed_taps).to contain_exactly("homebrew/allowed")
    end

    it "normalises a `user/homebrew-repository` entry to a canonical tap name" do
      allow(Homebrew::EnvConfig).to receive(:allowed_taps).and_return("User/homebrew-Repo")
      expect(described_class.allowed_taps).to contain_exactly("user/repo")
    end

    it "preserves a remote URL entry verbatim" do
      allow(Homebrew::EnvConfig).to receive(:allowed_taps).and_return("https://gitlab.com/other/repo")
      expect(described_class.allowed_taps).to contain_exactly("https://gitlab.com/other/repo")
    end

    it "warns about and ignores an invalid tap name", :aggregate_failures do
      allow(Homebrew::EnvConfig).to receive(:allowed_taps).and_return("not-a-tap")
      expect { expect(described_class.allowed_taps).to be_empty }.to output(/Invalid tap name/).to_stderr
    end
  end

  describe "::forbidden_taps" do
    before { allow(Homebrew::EnvConfig).to receive(:forbidden_taps).and_return("homebrew/forbidden") }

    it "returns the references from the environment" do
      expect(described_class.forbidden_taps).to contain_exactly("homebrew/forbidden")
    end
  end

  describe "::remote_reference?" do
    it "recognises scp-like syntax without a `user@`" do
      expect(described_class.remote_reference?("ssh_host:/srv/git/homebrew-custom_tap")).to be true
    end

    it "recognises scp-like syntax with a `user@`" do
      expect(described_class.remote_reference?("git@github.com:user/homebrew-repo")).to be true
    end

    it "treats a `user/repository` tap name as not a remote reference" do
      expect(described_class.remote_reference?("user/repo")).to be false
    end

    it "treats a bare `@`-containing string as not a remote reference" do
      expect(described_class.remote_reference?("foo@bar")).to be false
    end

    it "treats a `host:` with an empty path as not a remote reference" do
      expect(described_class.remote_reference?("host:")).to be false
    end
  end

  describe "::normalize_remote" do
    it "keeps an explicit port on a GitHub remote rather than turning it into a path" do
      expect(described_class.normalize_remote("https://github.com:443/Homebrew/homebrew-core"))
        .to eq("https://github.com:443/homebrew/homebrew-core")
    end
  end

  describe "::remote_to_reference" do
    it "keeps the normalised remote when its repository is not a valid tap name" do
      expect(described_class.remote_to_reference("https://example.com/../Foo"))
        .to eq("https://example.com/../foo")
    end
  end

  describe "::same_remote?" do
    it "ignores a GitHub `.git` suffix, trailing slash and case" do
      expect(described_class.same_remote?("https://github.com/Homebrew/homebrew-core.git/",
                                          "https://github.com/homebrew/homebrew-core")).to be true
    end

    it "ignores a `.git` suffix on GitLab remotes" do
      expect(described_class.same_remote?("https://gitlab.com/other/repo.git",
                                          "https://gitlab.com/other/repo")).to be true
    end

    it "ignores a `.git` suffix on Codeberg remotes" do
      expect(described_class.same_remote?("https://codeberg.org/other/repo.git",
                                          "https://codeberg.org/other/repo")).to be true
    end

    it "ignores a trailing slash on GitLab remotes" do
      expect(described_class.same_remote?("https://gitlab.com/other/repo/",
                                          "https://gitlab.com/other/repo")).to be true
    end

    it "ignores a trailing slash on Codeberg remotes" do
      expect(described_class.same_remote?("https://codeberg.org/other/repo/",
                                          "https://codeberg.org/other/repo")).to be true
    end

    it "keeps a `.git` suffix and trailing slash significant on a self-hosted remote" do
      expect(described_class.same_remote?("https://git.example.com/other/repo.git/",
                                          "https://git.example.com/other/repo")).to be false
    end

    it "still matches non-GitHub remotes case-insensitively" do
      expect(described_class.same_remote?("https://gitlab.com/other/repo",
                                          "https://GitLab.com/Other/Repo")).to be true
    end

    it "keeps non-GitHub remotes with different paths distinct" do
      expect(described_class.same_remote?("https://gitlab.com/other/repo",
                                          "https://gitlab.com/other/other-repo")).to be false
    end

    it "treats a GitHub SSH SCP remote the same as HTTPS" do
      expect(described_class.same_remote?("git@github.com:Homebrew/homebrew-core",
                                          "https://github.com/Homebrew/homebrew-core")).to be true
    end

    it "treats a GitHub ssh:// remote the same as HTTPS" do
      expect(described_class.same_remote?("ssh://git@github.com/Homebrew/homebrew-core",
                                          "https://github.com/Homebrew/homebrew-core")).to be true
    end

    it "treats a GitHub git:// remote the same as HTTPS" do
      expect(described_class.same_remote?("git://github.com/Homebrew/homebrew-core",
                                          "https://github.com/Homebrew/homebrew-core")).to be true
    end

    it "treats a GitHub SSH SCP remote with .git suffix the same as HTTPS" do
      expect(described_class.same_remote?("git@github.com:Homebrew/homebrew-core.git",
                                          "https://github.com/Homebrew/homebrew-core")).to be true
    end

    it "keeps a different host distinct" do
      expect(described_class.same_remote?("https://evil.example/Homebrew/homebrew-core",
                                          "https://github.com/Homebrew/homebrew-core")).to be false
    end
  end

  describe "#matches_reference?" do
    let(:tap) { described_class.fetch("user", "repo") }

    it "matches a default-remote tap by its name" do
      expect(tap.matches_reference?("user/repo", remote: "https://github.com/user/homebrew-repo")).to be true
    end

    it "matches a default-remote tap whose remote has a `.git` suffix" do
      expect(tap.matches_reference?("user/repo", remote: "https://github.com/user/homebrew-repo.git")).to be true
    end

    it "does not match a custom-remote tap by its name" do
      expect(tap.matches_reference?("user/repo", remote: "https://gitlab.com/other/repo")).to be false
    end

    it "matches a custom-remote tap by its remote URL" do
      expect(tap.matches_reference?("https://gitlab.com/other/repo", remote: "https://gitlab.com/other/repo"))
        .to be true
    end

    it "matches a tap by its local path remote" do
      expect(tap.matches_reference?("/Users/me/homebrew-tap", remote: "/Users/me/homebrew-tap")).to be true
    end

    it "matches a GitHub SSH-remote tap by its name" do
      expect(tap.matches_reference?("user/repo", remote: "git@github.com:user/homebrew-repo")).to be true
    end

    it "matches a GitHub SSH-remote tap by its HTTPS URL reference" do
      expect(tap.matches_reference?("https://github.com/user/homebrew-repo",
                                    remote: "git@github.com:user/homebrew-repo")).to be true
    end
  end

  describe "#allowed_by_env?" do
    before { allow(Homebrew::EnvConfig).to receive(:allowed_taps).and_return("user/repo") }

    it "does not allow a name-matched tap fetched from a custom remote" do
      expect(described_class.fetch("user", "repo").allowed_by_env?(remote: "https://evil.example/repo")).to be false
    end

    it "does not implicitly allow an official tap fetched from a custom remote" do
      expect(described_class.fetch("Homebrew",
                                   "foo").allowed_by_env?(remote: "https://evil.example/repo")).to be false
    end
  end

  describe "#implicitly_trusted?" do
    it "is true for an official tap on its default remote" do
      expect(described_class.fetch("Homebrew", "foo")
        .implicitly_trusted?(remote: "https://github.com/Homebrew/homebrew-foo")).to be true
    end

    it "is false for an official tap on a custom remote" do
      expect(described_class.fetch("Homebrew", "foo").implicitly_trusted?(remote: "https://evil.example/repo"))
        .to be false
    end

    it "is true for homebrew/core in API mode regardless of remote" do
      with_env(HOMEBREW_NO_INSTALL_FROM_API: nil) do
        expect(CoreTap.instance.implicitly_trusted?(remote: "https://evil.example/core")).to be true
      end
    end

    it "is true for a homebrew/core Git checkout whose remote has a `.git` suffix" do
      with_env(HOMEBREW_NO_INSTALL_FROM_API: "1") do
        expect(CoreTap.instance.implicitly_trusted?(remote: "https://github.com/Homebrew/homebrew-core.git"))
          .to be true
      end
    end

    it "is false for a homebrew/core Git checkout from a non-official remote" do
      with_env(HOMEBREW_NO_INSTALL_FROM_API: "1") do
        expect(CoreTap.instance.implicitly_trusted?(remote: "https://evil.example/core")).to be false
      end
    end

    it "accepts the configured HOMEBREW_CORE_GIT_REMOTE as official" do
      with_env(HOMEBREW_NO_INSTALL_FROM_API: "1", HOMEBREW_CORE_GIT_REMOTE: "https://mirror.example/core") do
        expect(CoreTap.instance.implicitly_trusted?(remote: "https://mirror.example/core")).to be true
      end
    end
  end

  describe "#forbidden_by_env?" do
    before { allow(Homebrew::EnvConfig).to receive(:forbidden_taps).and_return("https://github.com/evil/homebrew-tap") }

    it "forbids any locally-named tap fetched from a forbidden remote URL" do
      expect(described_class.fetch("notevil", "tap").forbidden_by_env?(remote: "https://github.com/evil/homebrew-tap"))
        .to be true
    end
  end

  specify "attributes", :aggregate_failures do
    expect(homebrew_foo_tap).to have_attributes({
      user:       "Homebrew",
      repository: "foo",
      name:       "homebrew/foo",
      path:       path,
    })
    expect(homebrew_foo_tap).to be_installed
    expect(homebrew_foo_tap).to be_official
    expect(homebrew_foo_tap).not_to be_a_core_tap
  end

  describe "#issues_url" do
    let!(:t) { described_class.fetch("someone", "foo") }

    let(:test_path) { HOMEBREW_TAP_DIRECTORY/"someone/homebrew-foo" }

    before do
      test_path.mkpath
      cd test_path do
        system "git", "init"
        system "git", "remote", "add", "origin", "https://github.com/someone/homebrew-foo"
      end
    end

    after { FileUtils.rm_rf(test_path.parent) }

    specify "returns the issues URL", :aggregate_failures do
      expect(t.issues_url).to eq("https://github.com/someone/homebrew-foo/issues")
      expect(homebrew_foo_tap.issues_url).to eq("https://github.com/Homebrew/homebrew-foo/issues")

      (HOMEBREW_TAP_DIRECTORY/"someone/homebrew-no-git").mkpath
      expect(described_class.fetch("someone", "no-git").issues_url).to be_nil
    end
  end

  describe "tap contents" do
    before do
      setup_tap_files

      allow(Homebrew::Trust).to receive(:trusted_tap?).with(homebrew_foo_tap).and_return(true)
      allow(homebrew_foo_tap).to receive_messages(
        cask_tokens:     [],
        remote:          "https://github.com/Homebrew/homebrew-foo",
        custom_remote?:  false,
        private?:        false,
        git_head:        "abc123",
        git_last_commit: "1 day ago",
        git_branch:      "main",
      )
    end

    it "lists tap contents and recognises formula files", :aggregate_failures do
      expect(homebrew_foo_tap).to have_attributes({
        formula_files:       [formula_file],
        formula_names:       ["homebrew/foo/foo"],
        alias_files:         [alias_file],
        aliases:             ["homebrew/foo/bar"],
        alias_table:         { "homebrew/foo/bar" => "homebrew/foo/foo" },
        alias_reverse_table: { "homebrew/foo/foo" => ["homebrew/foo/bar"] },
        formula_renames:     { "oldname" => "foo" },
        tap_migrations:      { "removed-formula" => "homebrew/foo" },
        command_files:       [cmd_file],
      })
      expect(homebrew_foo_tap.to_hash).to eq({
        "name"          => "homebrew/foo",
        "user"          => "Homebrew",
        "repo"          => "foo",
        "repository"    => "foo",
        "path"          => path.to_s,
        "installed"     => true,
        "official"      => true,
        "trusted"       => true,
        "formula_names" => ["homebrew/foo/foo"],
        "cask_tokens"   => [],
        "formula_files" => [formula_file.to_s],
        "cask_files"    => [],
        "command_files" => [cmd_file.to_s],
        "remote"        => "https://github.com/Homebrew/homebrew-foo",
        "custom_remote" => false,
        "private"       => false,
        "HEAD"          => "abc123",
        "last_commit"   => "1 day ago",
        "branch"        => "main",
      })
      expect(homebrew_foo_tap).to have_formula_file("Formula/foo.rb")
      expect(homebrew_foo_tap).not_to have_formula_file("bar.rb")
      expect(homebrew_foo_tap).not_to have_formula_file("Formula/baz.sh")
    end
  end

  describe "#prefix_to_versioned_formulae_names" do
    it "groups versioned full formulae with their matching full formula" do
      homebrew_foo_tap.clear_cache
      allow(homebrew_foo_tap).to receive(:formula_names).and_return(["foo@2.0", "foo-full", "foo@2.0-full"])

      expect(homebrew_foo_tap.prefix_to_versioned_formulae_names)
        .to include("foo" => ["foo@2.0"], "foo-full" => ["foo@2.0-full"])
    end
  end

  describe "#remote" do
    it "returns the remote URL", :aggregate_failures do
      setup_git_repo

      expect(homebrew_foo_tap.remote).to eq("https://github.com/Homebrew/homebrew-foo")
      expect(homebrew_foo_tap).not_to have_custom_remote
    end

    it "recognises a public repository" do
      services_tap = described_class.fetch("Homebrew", "test-bot")
      init_remote(services_tap.path, "https://github.com/Homebrew/homebrew-test-bot")
      api_url = URI("https://api.github.com/repos/Homebrew/homebrew-test-bot")
      allow(GitHub::API).to receive(:open_rest).with(api_url).and_yield({ "private" => false })
      expect(services_tap).not_to be_private
    end

    it "returns nil if the Tap is not a Git repository" do
      expect(homebrew_foo_tap.remote).to be_nil
    end

    it "reads the remote from .git/config even when Git is unavailable" do
      setup_git_repo
      allow(Utils::Git).to receive(:available?).and_return(false)
      expect(homebrew_foo_tap.remote).to eq("https://github.com/Homebrew/homebrew-foo")
    end
  end

  describe "#remote_repo" do
    it "returns the remote https repository", :aggregate_failures do
      setup_git_repo

      expect(homebrew_foo_tap.remote_repository).to eq("Homebrew/homebrew-foo")

      services_tap = described_class.fetch("Homebrew", "test-bot")
      services_tap.path.mkpath
      services_tap.path.cd do
        system "git", "init"
        system "git", "remote", "add", "origin", "https://github.com/Homebrew/homebrew-bar"
      end
      expect(services_tap.remote_repository).to eq("Homebrew/homebrew-bar")
    end

    it "returns the remote ssh repository", :aggregate_failures do
      setup_git_repo

      expect(homebrew_foo_tap.remote_repository).to eq("Homebrew/homebrew-foo")

      services_tap = described_class.fetch("Homebrew", "test-bot")
      services_tap.path.mkpath
      services_tap.path.cd do
        system "git", "init"
        system "git", "remote", "add", "origin", "git@github.com:Homebrew/homebrew-bar"
      end
      expect(services_tap.remote_repository).to eq("Homebrew/homebrew-bar")
    end

    it "returns nil if the Tap is not a Git repository" do
      expect(homebrew_foo_tap.remote_repository).to be_nil
    end

    it "reads the remote repository from .git/config even when Git is unavailable" do
      setup_git_repo
      allow(Utils::Git).to receive(:available?).and_return(false)
      expect(homebrew_foo_tap.remote_repository).to eq("Homebrew/homebrew-foo")
    end
  end

  describe "#custom_remote?" do
    subject(:tap) { described_class.fetch("Homebrew", "test-bot") }

    let(:remote) { nil }

    before do
      tap.path.mkpath
      system "git", "-C", tap.path, "init"
      system "git", "-C", tap.path, "remote", "add", "origin", remote if remote
    end

    context "if no remote is available" do
      it "returns true" do
        expect(tap).to have_attributes(remote: be_nil, custom_remote?: be(true))
      end
    end

    context "when using the default remote" do
      let(:remote) { "https://github.com/Homebrew/homebrew-test-bot" }

      it(:custom_remote?) { expect(tap.custom_remote?).to be false }
    end

    context "when the default remote has a `.git` suffix" do
      let(:remote) { "https://github.com/Homebrew/homebrew-test-bot.git" }

      it(:custom_remote?) { expect(tap.custom_remote?).to be false }
    end

    context "when using the SSH SCP remote for the same repository" do
      let(:remote) { "git@github.com:Homebrew/homebrew-test-bot" }

      it(:custom_remote?) { expect(tap.custom_remote?).to be false }
    end

    context "when using a truly non-default remote" do
      let(:remote) { "https://gitlab.com/Homebrew/homebrew-test-bot" }

      it(:custom_remote?) { expect(tap.custom_remote?).to be true }
    end
  end

  def init_remote(directory, url)
    directory.mkpath
    system "git", "-C", directory.to_s, "init"
    system "git", "-C", directory.to_s, "remote", "add", "origin", url
  end

  shared_context "with redirect taps" do
    let(:repository) { "redirect-#{SecureRandom.hex(8)}" }
    let(:tap) { described_class.fetch("attacker", repository) }
    let!(:old_path) { tap.path }
    let(:victim_path) { described_class.fetch("victim", repository).path }

    after do
      FileUtils.rm_rf old_path.parent
      FileUtils.rm_rf victim_path.parent
    end
  end

  describe "#update_remote_from_git_redirect!" do
    def expect_refused_redirect(tap, destination)
      expect do
        tap.update_remote_from_git_redirect!("warning: redirecting to #{destination}\n", quiet: true)
      end.to raise_error(TapRedirectNotAllowedError)
    end

    context "with a real SSH clone" do
      include_context "with redirect taps"

      before do
        source_repo = mktmpdir/"source"
        system "git", "init", "-q", source_repo.to_s
        system "git", "-C", source_repo.to_s, "commit", "-q", "--allow-empty", "-m", "initial"
        relay = write_test_file(source_repo.parent/"ssh-relay", <<~SH)
          #!/bin/sh
          printf '%s\\n' 'warning: redirecting to https://github.com/victim/homebrew-#{repository}' >&2
          exec #{Utils::Git.git.to_s.shellescape} upload-pack #{source_repo.to_s.shellescape}
        SH
        relay.chmod(0755)
        ENV["GIT_SSH_COMMAND"] = relay.to_s.shellescape
        ENV["GIT_SSH_VARIANT"] = "simple"
      end

      it "refuses a forged redirect", :aggregate_failures, :trust_store do
        expect { tap.install(clone_target: "ssh://attacker.example/homebrew-#{repository}", quiet: true) }
          .to raise_error(TapRedirectNotAllowedError)
        expect(tap).not_to be_installed
        expect(victim_path).not_to exist
      end
    end

    context "with an untrusted third-party rename from a non-GitHub remote" do
      let(:repository) { "redirect-#{SecureRandom.hex(8)}" }

      let(:test_tap) { described_class.fetch("attacker", repository) }

      let!(:old_path) { test_tap.path }

      let!(:new_path) { described_class.fetch("victim", repository).path }

      after do
        FileUtils.rm_rf old_path.parent if old_path
        FileUtils.rm_rf new_path.parent if new_path
      end

      it "refuses the rename", :aggregate_failures, :trust_store do
        init_remote(old_path, "ssh://attacker.example/homebrew-#{repository}")

        expect_refused_redirect(test_tap, "https://github.com/victim/homebrew-#{repository}")
        expect([test_tap.name, test_tap.path,
                Utils.popen_read("git", "-C", old_path, "config", "remote.origin.url").chomp])
          .to eq(["attacker/#{repository}", old_path, "ssh://attacker.example/homebrew-#{repository}"])
      end
    end

    context "with a GitHub origin" do
      include_context "with redirect taps"

      it "refuses a tap rename from an unauthenticated GitHub remote", :trust_store do
        init_remote(old_path, "http://github.com/attacker/homebrew-#{repository}")

        expect_refused_redirect(tap, "https://github.com/victim/homebrew-#{repository}")
      end

      it "refuses a tap rename when Git rewrites a GitHub origin to another host", :trust_store do
        init_remote(old_path, "https://github.com/attacker/homebrew-#{repository}")
        system "git", "-C", old_path.to_s, "config", "url.ssh://attacker.example/.insteadOf", "https://github.com/"

        expect_refused_redirect(tap, "https://github.com/victim/homebrew-#{repository}")
      end
    end

    context "when the destination has no trust" do
      let(:repository) { "redirect-#{SecureRandom.hex(8)}" }

      let(:test_tap) { described_class.fetch("untrustedold", repository) }

      let(:old_path) { test_tap.path }

      let(:new_path) { described_class.fetch("untrustednew", repository).path }

      before do
        require "trust"

        old_path
        new_path
        init_remote(old_path, "https://github.com/untrustedold/homebrew-#{repository}")

        test_tap.update_remote_from_git_redirect!(
          "warning: redirecting to https://github.com/untrustednew/homebrew-#{repository}\n",
          quiet: true,
        )
      end

      after do
        FileUtils.rm_rf old_path.parent if old_path
        FileUtils.rm_rf new_path.parent if new_path
      end

      it "follows an untrusted rename", :trust_store do
        expect([test_tap.name, test_tap.path, Homebrew::Trust.trusted_tap?(test_tap)])
          .to eq(["untrustednew/#{repository}", new_path, false])
      end
    end

    context "with an authenticated GitHub SSH remote" do
      let(:repository) { "redirect-#{SecureRandom.hex(8)}" }

      let(:tap) { described_class.fetch("untrustedold", repository) }

      let!(:old_path) { tap.path }

      let(:new_path) { described_class.fetch("untrustednew", repository).path }

      before { init_remote(old_path, "git@github.com:untrustedold/homebrew-#{repository}") }

      after do
        FileUtils.rm_rf old_path.parent if old_path
        FileUtils.rm_rf new_path.parent if new_path
      end

      it "follows a tap rename", :trust_store do
        message = "warning: redirecting to https://github.com/untrustednew/homebrew-#{repository}\n"
        expect { tap.update_remote_from_git_redirect!(message, quiet: true) }
          .to change(tap, :name).from("untrustedold/#{repository}").to("untrustednew/#{repository}")
      end
    end

    context "with a trusted destination formula" do
      let(:repository) { "redirect-#{SecureRandom.hex(8)}" }

      let(:tap) { described_class.fetch("untrustedold", repository) }

      let!(:old_path) { tap.path }

      let(:new_path) { described_class.fetch("trustednew", repository).path }

      before do
        require "trust"
        init_remote(old_path, "https://github.com/untrustedold/homebrew-#{repository}")
        Homebrew::Trust.trust!(:formula, "trustednew/#{repository}/tool")
      end

      after do
        Homebrew::Trust.clear!(:formula)
        FileUtils.rm_rf old_path.parent if old_path
        FileUtils.rm_rf new_path.parent if new_path
      end

      it "refuses an untrusted rename", :trust_store do
        expect_refused_redirect(tap, "https://github.com/trustednew/homebrew-#{repository}")
      end
    end

    context "with an untrusted redirect to an existing remote trust entry" do
      let(:repository) { "redirect-#{SecureRandom.hex(8)}" }

      let(:test_tap) { described_class.fetch("untrustedold", repository) }

      before do
        require "trust"

        init_remote(test_tap.path, "https://github.com/untrustedold/homebrew-#{repository}")
      end

      after do
        Homebrew::Trust.clear!(:tap)
        FileUtils.rm_rf test_tap.path.parent if test_tap
      end

      it "refuses the redirect", :trust_store do
        Homebrew::Trust.trust!(:tap, "ssh://trusted.example/homebrew-#{repository}")

        expect_refused_redirect(test_tap, "ssh://trusted.example/homebrew-#{repository}")
      end
    end

    context "with a same-name redirect and existing formula trust" do
      let(:repository) { "redirect-#{SecureRandom.hex(8)}" }

      let(:test_tap) { described_class.fetch("formulaold", repository) }

      before do
        require "trust"

        init_remote(test_tap.path, "https://github.com/formulaold/homebrew-#{repository}")
        Homebrew::Trust.trust!(:formula, "formulaold/#{repository}/tool")
      end

      after do
        Homebrew::Trust.clear!(:formula)
        FileUtils.rm_rf test_tap.path.parent if test_tap
      end

      it "refuses the redirect", :trust_store do
        warning = "warning: redirecting to ssh://example.test/homebrew-#{repository}\n"
        expect { test_tap.update_remote_from_git_redirect!(warning, quiet: true) }
          .to raise_error(TapRedirectNotAllowedError)
      end
    end

    context "with an untrusted checkout" do
      let(:repository) { "redirect-#{SecureRandom.hex(8)}" }

      let(:test_tap) { described_class.fetch("untrustedredirect", repository) }

      let!(:old_path) { test_tap.path }

      let!(:new_path) { described_class.fetch("Homebrew", repository).path }

      after do
        FileUtils.rm_rf old_path.parent if old_path
        FileUtils.rm_rf new_path if new_path
      end

      it "refuses to promote it to an official tap", :aggregate_failures, :trust_store do
        init_remote(old_path, "ssh://example.test/homebrew-#{repository}")

        expect_refused_redirect(test_tap, "https://github.com/Homebrew/homebrew-#{repository}")
        expect([test_tap.name, test_tap.path,
                Utils.popen_read("git", "-C", old_path, "config", "remote.origin.url").chomp])
          .to eq(["untrustedredirect/#{repository}", old_path, "ssh://example.test/homebrew-#{repository}"])
      end
    end

    context "with an explicitly trusted third-party checkout" do
      let(:repository) { "redirect-#{SecureRandom.hex(8)}" }

      let(:tap) { described_class.fetch("trustedredirect", repository) }

      let!(:old_path) { tap.path }

      let(:new_path) { described_class.fetch("Homebrew", repository).path }

      before do
        require "trust"
        init_remote(old_path, "ssh://example.test/homebrew-#{repository}")
        Homebrew::Trust.trust!(:tap, "ssh://example.test/homebrew-#{repository}")
      end

      after do
        Homebrew::Trust.clear!(:tap)
        FileUtils.rm_rf old_path.parent if old_path
        FileUtils.rm_rf new_path if new_path
      end

      it "refuses to promote it to an official tap", :trust_store do
        expect_refused_redirect(tap, "https://github.com/Homebrew/homebrew-#{repository}")
      end
    end

    shared_context "with a trusted default GitHub tap" do
      let(:tap) { described_class.fetch("oldowner", "foo") }

      before do
        require "trust"

        Homebrew::Trust.trust!(:tap, "oldowner/foo")
        Homebrew::Trust.trust!(:tap, "https://github.com/oldowner/homebrew-foo")
        Homebrew::Trust.trust!(:formula, "oldowner/foo/bar")
      end

      after do
        [:tap, :formula].each { |type| Homebrew::Trust.clear!(type) }
        FileUtils.rm_rf [HOMEBREW_TAP_DIRECTORY/"oldowner", HOMEBREW_TAP_DIRECTORY/"newowner"]
      end
    end

    context "with a trusted default GitHub tap", :trust_store do
      include_context "with a trusted default GitHub tap"

      before { init_remote(tap.path, "https://github.com/oldowner/homebrew-foo") }

      it "invalidates trust for the original tap and its formulae", :aggregate_failures do
        redirect = "warning: redirecting to https://github.com/newowner/homebrew-foo\n"
        tap.update_remote_from_git_redirect!(redirect, quiet: true)

        expect(Homebrew::Trust.trusted_entries(:tap)).to be_empty
        expect(Homebrew::Trust.trusted_entries(:formula)).to be_empty
      end
    end

    context "with a trusted default GitHub tap and a redirected name", :trust_store do
      include_context "with a trusted default GitHub tap"

      before do
        init_remote(tap.path, "https://github.com/oldowner/homebrew-foo")

        old_path

        new_path

        redirect = "warning: redirecting to https://github.com/newowner/homebrew-foo\n"
        tap.update_remote_from_git_redirect!(redirect, quiet: true)
      end

      let(:old_path) { tap.path }

      let(:new_path) { described_class.fetch("newowner", "foo").path }

      it "moves the tap to the new name", :aggregate_failures do
        expect(tap).to have_attributes(name: "newowner/foo", path: new_path)
        expect(new_path).to be_a_directory
        expect(old_path).not_to exist
        expect(Utils.popen_read("git", "-C", tap.path, "config", "remote.origin.url").chomp)
          .to eq("https://github.com/newowner/homebrew-foo")
      end
    end

    shared_context "when installed receipts name the redirected tap" do
      let(:tap) { described_class.fetch("oldreceipts", "foo") }

      let(:other_tap_tabfile) { HOMEBREW_CELLAR/"other-formula/1.0/INSTALL_RECEIPT.json" }

      def redirect_output = "warning: redirecting to https://github.com/newreceipts/homebrew-foo\n"

      def formula_tabfile = HOMEBREW_CELLAR/"redirected-formula/1.0/INSTALL_RECEIPT.json"

      def cask_tabfile = HOMEBREW_PREFIX/"Caskroom/redirected-cask/.metadata/INSTALL_RECEIPT.json"

      def write_receipts
        {
          formula_tabfile   => [Tab, tap.path/"Formula/redirected-formula.rb"],
          cask_tabfile      => [Cask::Tab, tap.path/"Casks/redirected-cask.rb"],
          other_tap_tabfile => [Tab, described_class.fetch("otherreceipts", "foo").path/"Formula/other-formula.rb"],
        }.each do |tabfile, (tab_class, source_path)|
          tabfile.dirname.mkpath
          tab = tab_class.empty
          tab.tabfile = tabfile
          tab.tap = described_class.from_path(source_path)
          tab.source["path"] = source_path.to_s
          tab.write
        end
      end

      after do
        FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"oldreceipts"
        FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"newreceipts"
      end

      def redirected_receipt(tabfile)
        tap.update_remote_from_git_redirect!(redirect_output, quiet: true)
        JSON.parse(tabfile.read)
      end
    end

    context "when installed receipts name the redirected tap", :trust_store do
      include_context "when installed receipts name the redirected tap"

      before do
        init_remote(tap.path, "https://github.com/oldreceipts/homebrew-foo")
        write_receipts
      end

      it "updates the tap in an installed formula's receipt" do
        expect(redirected_receipt(formula_tabfile).dig("source", "tap")).to eq("newreceipts/foo")
      end

      it "updates the path in an installed formula's receipt" do
        expect(redirected_receipt(formula_tabfile).dig("source", "path"))
          .to eq((tap.path/"Formula/redirected-formula.rb").to_s)
      end

      it "updates the tap in an installed cask's receipt" do
        expect(redirected_receipt(cask_tabfile).dig("source", "tap")).to eq("newreceipts/foo")
      end

      it "updates the path in an installed cask's receipt" do
        expect(redirected_receipt(cask_tabfile).dig("source", "path"))
          .to eq((tap.path/"Casks/redirected-cask.rb").to_s)
      end

      it "leaves receipts from other taps unchanged" do
        expect(redirected_receipt(other_tap_tabfile).dig("source", "tap")).to eq("otherreceipts/foo")
      end

      it "warns and updates the other receipts when one cannot be read", :aggregate_failures do
        formula_tabfile.write "not JSON"
        Tab.clear_cache

        expect { tap.update_remote_from_git_redirect!(redirect_output, quiet: true) }
          .to output(/Failed to update the receipt for .*redirected-formula/).to_stderr
        expect(JSON.parse(cask_tabfile.read).dig("source", "tap")).to eq("newreceipts/foo")
      end

      it "warns and updates the other receipts when another cask cannot be loaded", :aggregate_failures do
        write_test_file(HOMEBREW_PREFIX/"Caskroom/other-cask/.metadata/config.json", "not JSON")

        expect { tap.update_remote_from_git_redirect!(redirect_output, quiet: true) }
          .to output(/Failed to update the receipt for other-cask/).to_stderr
        expect(JSON.parse(cask_tabfile.read).dig("source", "tap")).to eq("newreceipts/foo")
      end
    end

    context "when installed receipts name the redirected tap with a cask installed from the old name", :trust_store do
      include_context "when installed receipts name the redirected tap"

      before do
        init_remote(tap.path, "https://github.com/oldreceipts/homebrew-foo")
        write_receipts
        require "cask/installer"

        allow(GitHub).to receive(:private_repo?).and_return(true)
        FileUtils.mkdir_p tap.path/"Casks"
        FileUtils.cp TEST_FIXTURE_DIR/"cask/Casks/local-caffeine.rb", tap.path/"Casks"
        Homebrew::Trust.trust!(:tap, tap.name)
        Cask::Installer.new(Cask::CaskLoader.load("#{tap}/local-caffeine")).install

        tap.update_remote_from_git_redirect!(redirect_output, quiet: true)
        Homebrew::Trust.trust!(:tap, tap.name)
      end

      it "finds upgrades from the new name", :cask do
        cask_file = tap.path/"Casks/local-caffeine.rb"
        cask_file.write cask_file.read.sub('version "1.2.3"', 'version "2.0.0"')

        expect(Cask::Caskroom.casks(tokens: ["local-caffeine"]).fetch(0)).to be_outdated
      end
    end

    context "when installed receipts name the redirected tap and the redirect is refused", :trust_store do
      include_context "when installed receipts name the redirected tap"

      before do
        init_remote(tap.path, "https://github.com/oldreceipts/homebrew-foo")
        write_receipts
        allow(Homebrew::EnvConfig).to receive(:forbidden_taps).and_return("newreceipts/foo")

        begin
          tap.update_remote_from_git_redirect!(redirect_output, quiet: true)
        rescue TapRedirectNotAllowedError
          nil
        end
      end

      it "leaves receipts unchanged" do
        expect(JSON.parse(cask_tabfile.read).dig("source", "tap")).to eq("oldreceipts/foo")
      end
    end

    context "when installed receipts name the redirected tap and a newly cloned tap is redirected", :trust_store do
      include_context "when installed receipts name the redirected tap"

      before do
        init_remote(tap.path, "https://github.com/oldreceipts/homebrew-foo")
        write_receipts
        FileUtils.rm_rf tap.path
        allow(GitHub).to receive(:private_repo?).and_return(false)
        allow(tap).to receive(:git_command!) do
          init_remote(tap.path, "https://github.com/oldreceipts/homebrew-foo")
          instance_double(SystemCommand::Result, stderr: redirect_output)
        end
      end

      it "leaves receipts unchanged" do
        tap.install(quiet: true)

        expect(JSON.parse(cask_tabfile.read).dig("source", "tap")).to eq("oldreceipts/foo")
      end
    end

    context "with a tap redirect" do
      let(:test_tap) { described_class.fetch("oldoutput", "foo") }

      before do
        require "trust"

        init_remote(test_tap.path, "https://github.com/oldoutput/homebrew-foo")
        Homebrew::Trust.trust!(:tap, "oldoutput/foo")
      end

      after do
        Homebrew::Trust.clear!(:tap)
        FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"oldoutput"
        FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"newoutput"
      end

      it "prints redirect and untrust messages", :aggregate_failures, :trust_store do
        expect($stderr).to receive(:ohai).with("Redirected tap oldoutput/foo to tap newoutput/foo")
        expect($stderr).to receive(:puts).with("Untrusted tap: oldoutput/foo")

        test_tap.update_remote_from_git_redirect!(
          "warning: redirecting to https://github.com/newoutput/homebrew-foo\n",
        )
      end
    end

    context "with a core cask checkout from a legacy remote" do
      let(:test_tap) { CoreCaskTap.instance }

      after do
        CoreCaskTap.instance.clear_cache
        FileUtils.rm_rf CoreCaskTap.instance.path
      end

      it "refuses to promote the checkout", :aggregate_failures, :trust_store do
        init_remote(test_tap.path, "https://github.com/caskroom/homebrew-cask")

        expect_refused_redirect(test_tap, "https://github.com/Homebrew/homebrew-cask")

        expect(Utils.popen_read("git", "-C", test_tap.path, "config", "remote.origin.url").chomp)
          .to eq("https://github.com/caskroom/homebrew-cask")
      end
    end

    context "when using the API" do
      let(:test_tap) { CoreCaskTap.instance }

      before do
        init_remote(test_tap.path, "https://github.com/Homebrew/homebrew-cask")
        allow(Homebrew::EnvConfig).to receive(:no_install_from_api?).and_return(false)

        test_tap.update_remote_from_git_redirect!("warning: redirecting to https://mirror.example/homebrew-cask\n",
                                                  quiet: true)
      end

      after do
        CoreCaskTap.instance.clear_cache
        FileUtils.rm_rf CoreCaskTap.instance.path
      end

      it "updates the same official tap remote", :trust_store do
        expect(Utils.popen_read("git", "-C", test_tap.path, "config", "remote.origin.url").chomp)
          .to eq("https://mirror.example/homebrew-cask")
      end
    end

    context "with an official tap" do
      let(:test_tap) { CoreCaskTap.instance }

      let!(:old_path) { test_tap.path }

      let!(:new_path) { described_class.fetch("newowner", "cask").path }

      before do
        init_remote(old_path, "https://github.com/Homebrew/homebrew-cask")
        allow(Homebrew::EnvConfig).to receive(:no_install_from_api?).and_return(false)
      end

      after do
        CoreCaskTap.instance.clear_cache
        FileUtils.rm_rf old_path if old_path
        FileUtils.rm_rf new_path.parent if new_path
      end

      it "refuses to move it to a third-party identity", :trust_store do
        expect do
          test_tap.update_remote_from_git_redirect!("warning: redirecting to https://github.com/newowner/homebrew-cask\n",
                                                    quiet: true)
        end.to raise_error(TapRedirectNotAllowedError)
      end
    end

    context "with a configured core mirror" do
      let(:tap) { CoreTap.instance }

      let(:old_path) { tap.path }

      let(:new_path) { CoreCaskTap.instance.path }

      after do
        CoreTap.instance.clear_cache
        if old_path
          FileUtils.rm_rf old_path/".git"
          old_path.mkpath
        end
        FileUtils.rm_rf new_path if new_path
      end

      it "refuses to promote it to another official tap", :trust_store do
        with_env(HOMEBREW_NO_INSTALL_FROM_API: "1", HOMEBREW_CORE_GIT_REMOTE: "https://mirror.example/core") do
          init_remote(old_path, "https://mirror.example/core")

          expect_refused_redirect(tap, "https://github.com/Homebrew/homebrew-cask")
        end
      end
    end

    context "with a redirect outside the allowlist" do
      let(:test_tap) { described_class.fetch("allowed", "foo") }

      before do
        allow(Homebrew::EnvConfig).to receive(:allowed_taps).and_return("https://allowed.example/homebrew-foo")

        init_remote(test_tap.path, "https://allowed.example/homebrew-foo")
      end

      after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"allowed" }

      it "refuses the redirect and preserves the original remote", :aggregate_failures do
        expect_refused_redirect(test_tap, "https://attacker.example/homebrew-foo")
        expect(Utils.popen_read("git", "-C", test_tap.path, "config", "remote.origin.url").chomp)
          .to eq("https://allowed.example/homebrew-foo")
      end
    end

    context "with a redirect to a forbidden tap" do
      let(:test_tap) { described_class.fetch("oldowner", "foo") }

      before do
        allow(Homebrew::EnvConfig).to receive(:forbidden_taps).and_return("attacker/foo")

        init_remote(test_tap.path, "https://github.com/oldowner/homebrew-foo")
      end

      after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"oldowner" }

      it "refuses the redirect and preserves the original remote", :aggregate_failures do
        expect_refused_redirect(test_tap, "https://github.com/attacker/homebrew-foo")
        expect(Utils.popen_read("git", "-C", test_tap.path, "config", "remote.origin.url").chomp)
          .to eq("https://github.com/oldowner/homebrew-foo")
      end
    end

    context "with a tap allowed by name" do
      let(:test_tap) { described_class.fetch("oldowner", "foo") }

      before do
        require "trust"

        allow(Homebrew::EnvConfig).to receive(:allowed_taps).and_return("newowner/foo")

        init_remote(test_tap.path, "https://github.com/oldowner/homebrew-foo")
        Homebrew::Trust.trust!(:tap, "oldowner/foo")

        redirect = "warning: redirecting to https://github.com/newowner/homebrew-foo\n"
        test_tap.update_remote_from_git_redirect!(redirect, quiet: true)
      end

      after do
        Homebrew::Trust.clear!(:tap)
        FileUtils.rm_rf [HOMEBREW_TAP_DIRECTORY/"oldowner", HOMEBREW_TAP_DIRECTORY/"newowner"]
      end

      it "applies the redirect", :aggregate_failures, :trust_store do
        expect(test_tap.name).to eq("newowner/foo")
        expect(Utils.popen_read("git", "-C", test_tap.path, "config", "remote.origin.url").chomp)
          .to eq("https://github.com/newowner/homebrew-foo")
      end
    end

    context "when the redirect target starts with a dash" do
      let(:test_tap) { described_class.fetch("dashy", "foo") }

      before do
        require "trust"

        init_remote(test_tap.path, "https://github.com/dashy/homebrew-foo")
        Homebrew::Trust.trust!(:tap, "dashy/foo")

        test_tap.update_remote_from_git_redirect!(
          "warning: redirecting to -u:evil\n",
          quiet: true,
        )
      end

      after do
        Homebrew::Trust.clear!(:tap)
        FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"dashy"
      end

      it "stores the target as the remote URL", :trust_store do
        expect(Utils.popen_read("git", "-C", test_tap.path, "config", "remote.origin.url").chomp).to eq("-u:evil")
      end
    end

    context "with a same-name redirect" do
      let(:test_tap) { described_class.fetch("samename", "foo") }

      before do
        require "trust"

        init_remote(test_tap.path, "https://github.com/samename/homebrew-foo")
      end

      after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"samename" }

      it "reports the new remote", :trust_store do
        redirect = "warning: redirecting to ssh://example.test/foo\n"
        expect { with_stderr_ohai { test_tap.update_remote_from_git_redirect!(redirect) } }
          .to output(%r{Redirected tap samename/foo remote to ssh://example\.test/foo\nNot trusted tap: samename/foo})
          .to_stderr
      end
    end
  end

  describe "#fix_remote_configuration" do
    context "with an installed tap" do
      include_context "with redirect taps"

      before do
        init_remote(tap.path, "https://github.com/attacker/homebrew-#{repository}")
        tap.remote
        allow(tap.git_repository).to receive(:origin_branch_name).and_return("main")
        result = instance_double(SystemCommand::Result,
                                 stderr: "warning: redirecting to https://github.com/victim/homebrew-#{repository}\n")
        allow(tap).to receive(:git_command!).and_return(result)
      end

      it "refuses to relabel it from a new custom remote", :trust_store do
        expect do
          tap.install(clone_target: "ssh://attacker.example/homebrew-#{repository}", custom_remote: true, quiet: true)
        end.to raise_error(TapRedirectNotAllowedError)
      end
    end

    context "with a requested remote" do
      let(:test_tap) { described_class.fetch("dashy", "foo") }

      before do
        test_tap.path.mkpath
        allow(test_tap).to receive(:remote)
        allow(SystemCommand).to receive(:safe_system)
      end

      after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"dashy" }

      it "terminates options before the remote" do
        expect(SystemCommand).to receive(:safe_system)
          .with("git", "remote", "set-url", "origin", "--end-of-options", "-u:evil")

        test_tap.fix_remote_configuration(requested_remote: "-u:evil")
      end
    end

    context "when the remote renamed its default branch" do
      let(:test_tap) { described_class.fetch("someone", "branchy") }

      before do
        touch path/"README"
        setup_git_repo
        test_tap.path.dirname.mkpath
        system "git", "clone", path.to_s, test_tap.path.to_s
        system "git", "-C", path.to_s, "branch", "-m", "trunk"
      end

      after { FileUtils.rm_rf test_tap.path.parent }

      it "renames the local branch to match", :aggregate_failures do
        expect { with_stderr_ohai { test_tap.fix_remote_configuration } }
          .to output(%r{someone/branchy: changed default branch name from \S+ to trunk}).to_stderr
        expect(test_tap.git_branch).to eq("trunk")
      end
    end
  end

  specify "Git variant" do
    touch path/"README"
    setup_git_repo

    expect(homebrew_foo_tap).to have_attributes(
      git_head:        "0453e16c8e3fac73104da50927a86221ca0740c2",
      git_last_commit: match(/\A\d+ .+ ago\Z/),
    )
  end

  describe "#clear_cache" do
    it "forgets the Git HEAD" do
      touch path/"README"
      setup_git_repo
      homebrew_foo_tap.git_head
      FileUtils.rm_r path/".git"
      homebrew_foo_tap.clear_cache

      expect(homebrew_foo_tap.git_head).to be_nil
    end
  end

  specify "#private?", :needs_network do
    expect(homebrew_foo_tap).to be_private
  end

  describe "#private? when GitHub cannot be asked" do
    it "assumes that a tap on its default remote is private" do
      setup_git_repo
      allow(GitHub).to receive(:private_repo?).with("Homebrew/homebrew-foo").and_raise(GitHub::API::Error)

      expect(homebrew_foo_tap).to be_private
    end
  end

  describe "#should_report_analytics?" do
    it "is true only for an installed public tap", :aggregate_failures do
      setup_git_repo
      allow(GitHub).to receive(:private_repo?).with("Homebrew/homebrew-foo").and_return(false)

      expect(homebrew_foo_tap.should_report_analytics?).to be(true)
      expect(described_class.fetch("someone", "missing").should_report_analytics?).to be(false)
    end
  end

  describe "#install" do
    def setup_verified_tap_files(cask_loaded, formula_loaded)
      require "trust"

      allow(Homebrew::EnvConfig).to receive_messages(developer?: false, no_require_tap_trust?: false)
      allow(Commands).to receive(:rebuild_commands_completion_list)
      setup_tap_files
      formula_file.write "File.write(#{formula_loaded.to_s.dump}, 'loaded')\n#{formula_file.read}"
      (path/"Casks").mkpath
      (path/"Casks/foo.rb").write <<~RUBY
        File.write(#{cask_loaded.to_s.dump}, "loaded")
        cask "foo" do
          version "1.0"
          sha256 :no_check
          url "https://example.com/foo-1.0.zip"
          depends_on :macos
          app "Foo.app"
        end
      RUBY
    end

    def install_verified_tap(tap)
      setup_git_repo
      tap.install clone_target: path, quiet: true, verify: true
    end

    shared_context "when verifying tap contents" do
      let(:tap) { described_class.fetch("thirdparty", "verification") }

      let(:cask_loaded) { HOMEBREW_CACHE/"cask-loaded" }

      def formula_loaded = HOMEBREW_CACHE/"formula-loaded"

      after do
        FileUtils.rm_rf tap.path.parent
      end
    end

    context "when verifying tap contents", :trust_store do
      include_context "when verifying tap contents"

      before { setup_verified_tap_files(cask_loaded, formula_loaded) }

      it "clones an untrusted tap without evaluating its formulae or casks or granting trust" do
        install_verified_tap(tap)

        expect([tap.installed?, formula_loaded.exist?, cask_loaded.exist?, Homebrew::Trust.trusted_entries(:tap)])
          .to eq([true, false, false, []])
      end

      it "does not warn that a successfully cloned untrusted tap was skipped" do
        expect { install_verified_tap(tap) }.not_to output(/Skipping .* because it is not trusted/).to_stderr
      end

      it "rejects invalid formulae in a trusted tap" do
        Homebrew::Trust.trust!(:tap, path.to_s)
        formula_file.write 'raise "Invalid formula"'

        expect { install_verified_tap(tap) }.to raise_error(RuntimeError, /invalid syntax in tap/)
      end

      it "rejects invalid casks in a trusted tap" do
        Homebrew::Trust.trust!(:tap, path.to_s)
        (path/"Casks/foo.rb").write 'raise "Invalid cask"'

        expect { install_verified_tap(tap) }.to raise_error(RuntimeError, /invalid syntax in tap/)
      end

      it "rejects invalid aliases even when the tap is untrusted" do
        alias_file.unlink
        FileUtils.ln_s "../Formula/missing.rb", alias_file

        expect { install_verified_tap(tap) }.to raise_error(RuntimeError, /invalid syntax in tap/)
      end
    end

    context "when verifying tap contents with individually trusted formulae and casks", :trust_store do
      include_context "when verifying tap contents"

      before do
        setup_verified_tap_files(cask_loaded, formula_loaded)

        Homebrew::Trust.trust!(:formula, "#{path}/foo")
        Homebrew::Trust.trust!(:cask, "#{path}/foo")
        (path/"Formula/untrusted.rb").write 'raise "Untrusted formula evaluated"'
        (path/"Casks/untrusted.rb").write 'raise "Untrusted cask evaluated"'
      end

      it "verifies those items and skips untrusted files" do
        install_verified_tap(tap)

        expect([tap.installed?, formula_loaded.exist?, cask_loaded.exist?, Homebrew::Trust.trusted_entries(:tap)])
          .to eq([true, true, true, []])
      end
    end

    it "disables terminal prompts for git commands" do
      require "system_command"

      expect(SystemCommand).to receive(:run!)
        .with("git", args: ["-c", "core.hooksPath=#{File::NULL}", "fetch"], chdir: path,
              env: { "GIT_TERMINAL_PROMPT" => "0" }, print_stderr: true)

      homebrew_foo_tap.git_command!(%w[fetch], chdir: path)
    end

    context "with Git hooks" do
      let(:hook_ran_path) { HOMEBREW_CACHE/"hook-ran" }

      before do
        setup_tap_files
        setup_git_repo

        hooks_path = HOMEBREW_CACHE/"hooks"
        hooks_path.mkpath
        (hooks_path/"post-checkout").write("#!/bin/sh\ntouch #{hook_ran_path}\n")
        (hooks_path/"post-checkout").chmod(0755)
        gitconfig_path = HOMEBREW_CACHE/"gitconfig"
        gitconfig_path.write("[core]\n\thooksPath = #{hooks_path}\n")
        ENV["GIT_CONFIG_GLOBAL"] = gitconfig_path.to_s
      end

      it "does not run the hooks" do
        clone_path = HOMEBREW_CACHE/"hooks-test-clone"
        homebrew_foo_tap.git_command!(["clone", path.to_s, clone_path.to_s])
        expect(hook_ran_path).not_to exist
      end
    end

    it "raises an error when the Tap is already tapped", :aggregate_failures do
      setup_git_repo
      already_tapped_tap = described_class.fetch("Homebrew", "foo")
      expect(already_tapped_tap).to be_installed
      expect { already_tapped_tap.install }.to raise_error(TapAlreadyTappedError)
    end

    it "raises an error when the Tap is already tapped with the right remote", :aggregate_failures do
      setup_git_repo
      already_tapped_tap = described_class.fetch("Homebrew", "foo")
      expect(already_tapped_tap).to be_installed
      right_remote = homebrew_foo_tap.remote
      expect { already_tapped_tap.install clone_target: right_remote }.to raise_error(TapAlreadyTappedError)
    end

    it "refuses a name-allowed tap cloned from a custom remote (no HOMEBREW_ALLOWED_TAPS bypass)",
       :aggregate_failures do
      allow(Homebrew::EnvConfig).to receive(:allowed_taps).and_return("user/repo")
      tap = described_class.fetch("user", "repo")

      expect { tap.install clone_target: "https://evil.example/repo" }.to raise_error(SystemExit)
      expect(tap).not_to be_installed
    end

    it "explains which restrictions refuse the tap" do
      allow(Homebrew::EnvConfig).to receive_messages(allowed_taps: "other/repo", forbidden_taps: "user/repo")

      expect { described_class.fetch("user", "repo").install }
        .to raise_error(SystemExit)
        .and output(<<~EOS).to_stderr
          Error: The installation of the user/homebrew-repo was requested but this tap
          was not allowed by you in `$HOMEBREW_ALLOWED_TAPS` and
          was forbidden by you in `$HOMEBREW_FORBIDDEN_TAPS`.
        EOS
    end

    it "raises an error when the remote doesn't match", :aggregate_failures do
      setup_git_repo
      already_tapped_tap = described_class.fetch("Homebrew", "foo")
      expect(already_tapped_tap).to be_installed
      wrong_remote = "#{homebrew_foo_tap.remote}-oops"
      expect { already_tapped_tap.install clone_target: wrong_remote }.to raise_error(TapRemoteMismatchError)
    end

    it "raises an error when the remote for Homebrew/core doesn't match HOMEBREW_CORE_GIT_REMOTE" do
      core_tap = described_class.fetch("Homebrew", "core")
      wrong_remote = "#{Homebrew::EnvConfig.core_git_remote}-oops"
      expect do
        core_tap.install clone_target: wrong_remote
      end.to raise_error(TapCoreRemoteMismatchError)
    end

    it "accepts a `Pathname` that matches HOMEBREW_CORE_GIT_REMOTE" do
      ENV["HOMEBREW_CORE_GIT_REMOTE"] = path.to_s
      core_tap = CoreTap.instance
      allow(core_tap).to receive(:remote).and_return(path.to_s)
      expect { core_tap.install clone_target: path }.to raise_error(TapAlreadyTappedError)
    end

    def setup_worktree_tap(tap, source_repository)
      allow(Commands).to receive(:rebuild_commands_completion_list)
      allow(CacheStoreDatabase).to receive(:use).and_call_original
      allow(CacheStoreDatabase).to receive(:use).with(:descriptions)
      allow(CacheStoreDatabase).to receive(:use).with(:cask_descriptions)
      allow(tap).to receive_messages(command_files: [], formula_files: [], cask_files: [],
                                     formula_names: [], cask_tokens: [], link_completions_and_manpages: nil)
      FileUtils.rm_rf tap.path
      HOMEBREW_REPOSITORY.mkpath
      (HOMEBREW_REPOSITORY/".git")
        .write "gitdir: #{source_repository}/.git/worktrees/#{HOMEBREW_REPOSITORY.basename}\n"
    end

    def expect_tap_worktree(tap, source_tap)
      source_tap.mkpath
      source_tap.cd do
        system "git", "init"
        FileUtils.touch "README.md"
        system "git", "add", "--all"
        system "git", "commit", "-m", "init"
      end

      expect(SystemCommand).to receive(:safe_system)
        .with("git", args: ["-c", "core.hooksPath=#{File::NULL}", "-C", source_tap,
                            "worktree", "add", "--detach", tap.path, "HEAD"])
        .and_wrap_original do
          tap.path.mkpath
          (tap.path/".git").write "gitdir: #{source_tap}/.git/worktrees/#{tap.full_repository.downcase}\n"
        end
    end

    def publish_readme(repository, message, branch = [])
      (repository/"README.md").write "#{message}\n"
      system "git", "-C", repository, "add", "README.md"
      system "git", "-C", repository, "commit", "-m", message
      system "git", "-C", repository, "push", *branch
    end

    def git_state(repository)
      [
        Utils.popen_read("git", "-C", repository, "rev-parse", "HEAD").chomp,
        Utils.popen_read("git", "-C", repository, "branch", "--show-current").chomp,
        Utils.popen_read("git", "-C", repository, "status", "--short"),
      ]
    end

    shared_context "with a brew worktree" do
      let(:tap) { CoreCaskTap.instance }

      def source_repository = HOMEBREW_PREFIX.parent/"source-repository"

      def source_tap = source_repository/"Library/Taps/#{tap.full_name.downcase}"

      after do
        FileUtils.rm_rf [source_repository, CoreCaskTap.instance.path]
      end
    end

    context "with a brew worktree and a fetched remote HEAD" do
      include_context "with a brew worktree"

      let!(:remote_head) do
        remote = mktmpdir/"tap-remote"
        publisher = mktmpdir/"tap-publisher"

        setup_worktree_tap(tap, source_repository)
        system "git", "init", "--bare", "--initial-branch=main", remote.to_s
        system "git", "clone", remote.to_s, publisher.to_s
        publish_readme(publisher, "source", %w[origin main])
        source_tap.parent.mkpath
        system "git", "clone", remote.to_s, source_tap.to_s
        publish_readme(publisher, "remote")
        system "git", "-C", source_tap, "fetch", "origin"
        (source_tap/"README.md").write "local\n"

        Utils.popen_read("git", "-C", publisher, "rev-parse", "HEAD").chomp
      end

      it "creates an official tap worktree from that revision" do
        source_state = git_state(source_tap)

        tap.install quiet: true

        expect([
          Utils.popen_read("git", "-C", tap.path, "rev-parse", "HEAD").chomp,
          git_state(source_tap),
          (source_tap/"README.md").read,
        ]).to eq([remote_head, source_state, "local\n"])
      end
    end

    context "with a brew worktree and core and cask taps in the source repository" do
      include_context "with a brew worktree"

      after do
        FileUtils.rm_rf CoreTap.instance.path
        (CoreTap.instance.path/"Formula").mkpath
      end

      it "creates both taps as worktrees" do
        [CoreTap.instance, CoreCaskTap.instance].each do |official_tap|
          setup_worktree_tap(official_tap, source_repository)
          expect_tap_worktree(official_tap, source_repository/"Library/Taps/#{official_tap.full_name.downcase}")

          official_tap.install
        end
      end
    end

    context "with a brew worktree and another brew worktree" do
      include_context "with a brew worktree"

      let(:source_worktree) { HOMEBREW_PREFIX.parent/"source-worktree" }

      let(:source_tap) { source_worktree/"Library/Taps/#{tap.full_name.downcase}" }

      let(:args) { ["-c", "core.hooksPath=#{File::NULL}", "-C", source_tap, "fetch", "origin", "HEAD"] }

      before do
        setup_worktree_tap(tap, source_repository)

        allow(Utils).to receive(:popen_read).and_call_original
        allow(Utils).to receive(:popen_read).with("git", "-C", HOMEBREW_REPOSITORY, "worktree", "list",
                                                  "--porcelain")
                                            .and_return("worktree #{source_worktree}\n")
        allow(Utils::Git).to receive(:ensure_installed!)
      end

      after { FileUtils.rm_rf source_worktree }

      it "creates a tap from its source repository", :aggregate_failures do
        expect(SystemCommand).to receive(:run)
          .with("git", args:, env: { "GIT_TERMINAL_PROMPT" => "0" }, print_stderr: false)
          .and_call_original
        expect_tap_worktree(tap, source_tap)
        tap.install
      end
    end

    context "with a brew worktree and an explicit clone target" do
      include_context "with a brew worktree"

      let(:git_command_call) do
        receive(:git_command!)
          .with(["clone", "--origin=origin", "--template=", "--config", "core.fsmonitor=false",
                 "--end-of-options", requested_remote, tap.path.to_s])
          .and_wrap_original do
            tap.path.mkpath
            (tap.path/".git").mkpath
            double(stderr: "")
          end
      end

      let(:requested_remote) { "https://example.com/Homebrew/homebrew-cask" }

      before do
        setup_worktree_tap(tap, source_repository)
        (source_tap/".git").mkpath
      end

      it "uses the requested remote for cask taps" do
        expect(tap).to git_command_call

        tap.install clone_target: requested_remote, force: true
      end
    end

    it "raises an error when run `brew tap --custom-remote` without a custom remote (already installed)",
       :aggregate_failures do
      setup_git_repo
      already_tapped_tap = described_class.fetch("Homebrew", "foo")
      expect(already_tapped_tap).to be_installed

      expect { already_tapped_tap.install clone_target: nil, custom_remote: true }
        .to raise_error(TapNoCustomRemoteError)
    end

    it "raises an error when run `brew tap --custom-remote` without a custom remote (not installed)",
       :aggregate_failures do
      not_tapped_tap = described_class.fetch("Homebrew", "bar")
      expect(not_tapped_tap).not_to be_installed

      expect do
        not_tapped_tap.install clone_target: nil, custom_remote: true
      end.to raise_error(TapNoCustomRemoteError)
    end

    specify "Git error", :aggregate_failures do
      tap = described_class.fetch("user", "repo")

      expect { tap.install clone_target: "file:///not/existed/remote/url" }.to raise_error(ErrorDuringExecution)

      expect(tap).not_to be_installed
      expect(HOMEBREW_TAP_DIRECTORY/"user").not_to exist
    end

    it "refuses a deprecated official tap" do
      expect { described_class.fetch("Homebrew", "apache").install }
        .to raise_error(SystemExit)
        .and output(%r{homebrew/apache was deprecated}).to_stderr
    end

    it "points a tap from the old Caskroom organisation at its new name" do
      expect { described_class.fetch("caskroom", "fonts").install }
        .to raise_error(SystemExit)
        .and output(%r{caskroom/fonts was moved\. Tap homebrew/cask-fonts instead\.}).to_stderr
    end

    it "explains that the cask tap is unnecessary when using the API", :aggregate_failures do
      allow(Homebrew::EnvConfig).to receive(:no_install_from_api?).and_return(false)
      expect(SystemCommand).not_to receive(:run!)

      expect { CoreCaskTap.instance.install }
        .to raise_error(SystemExit)
        .and output(%r{homebrew/cask does not need to be tapped because Homebrew uses its API}).to_stderr
    end

    it "includes the owner's contact details when refusing a forbidden tap", :aggregate_failures do
      ENV["HOMEBREW_FORBIDDEN_TAPS"] = "user/repo"
      ENV["HOMEBREW_FORBIDDEN_OWNER_CONTACT"] = "Ask the security team."
      expect(SystemCommand).not_to receive(:run!)

      expect { described_class.fetch("user", "repo").install }
        .to raise_error(SystemExit)
        .and output(/ in `\$HOMEBREW_FORBIDDEN_TAPS`\.\nAsk the security team\./).to_stderr
    end

    context "with a shallow clone" do
      let(:tap) { described_class.fetch("someone", "shallow") }

      let(:remote) { "file://#{path}" }

      before do
        touch path/"README"
        setup_git_repo
        system "git", "-C", path.to_s, "commit", "--allow-empty", "-m", "second"
        tap.path.dirname.mkpath
        system "git", "clone", "--depth=1", remote, tap.path.to_s
      end

      after { FileUtils.rm_rf tap.path.parent }

      it "fetches the rest of its history", :aggregate_failures do
        expect { with_stderr_ohai { tap.install(clone_target: remote) } }
          .to output(%r{Unshallowing someone/shallow}).to_stderr
        expect(tap.shallow?).to be(false)
      end
    end

    context "when tapping a private tap from its default remote" do
      let(:tap) { described_class.fetch("someone", "private") }

      before do
        touch path/"README"
        setup_git_repo
        setup_completion link: false
        # Clone the local repository rather than reaching GitHub.
        local_remotes = { tap.default_remote => "file://#{path}" }
        allow(SystemCommand).to receive(:run!).and_wrap_original do |run, executable, **options|
          run.call(executable, **options, args: options.fetch(:args).map { |arg| local_remotes.fetch(arg, arg) })
        end
        allow(Utils).to receive(:popen_read).and_call_original
        allow(Utils).to receive(:popen_read).with("git", "-C", tap.path, "config", "--get", "credential.helper")
                                            .and_return("")
      end

      after { FileUtils.rm_rf tap.path.parent }

      it "suggests an SSH remote to avoid repeated credential prompts" do
        expect { with_stderr_ohai { tap.install } }
          .to output(%r{git remote set-url origin git@github\.com:someone/homebrew-private\.git}).to_stderr
      end
    end
  end

  describe "#uninstall" do
    it "raises an error if the Tap is not available" do
      tap = described_class.fetch("Homebrew", "bar")
      expect { tap.uninstall }.to raise_error(TapUnavailableError)
    end

    context "with a worktree-installed tap" do
      let!(:test_tap) { CoreCaskTap.instance }

      let!(:source_tap) { HOMEBREW_PREFIX.parent/"source-tap" }

      before do
        FileUtils.rm_rf test_tap.path
        source_tap.mkpath
        (source_tap/".git").mkpath
        test_tap.path.mkpath
        (test_tap.path/".git").write "gitdir: #{source_tap}/.git/worktrees/#{test_tap.full_repository.downcase}\n"

        allow(test_tap).to receive_messages(contents: [], formula_names: [], cask_tokens: [])
      end

      after do
        FileUtils.rm_rf source_tap
        FileUtils.rm_rf CoreCaskTap.instance.path
      end

      it "removes Git worktree metadata" do
        expect(SystemCommand).to receive(:safe_system)
          .with("git", "-C", source_tap, "worktree", "remove", "--force", test_tap.path)

        test_tap.uninstall
      end
    end
  end

  describe "#install and #uninstall" do
    let(:tap) { described_class.fetch("Homebrew", "bar") }

    let(:files) do
      %w[
        share/man/man1/brew-tap-cmd.1
        etc/bash_completion.d/brew-tap-cmd
        share/zsh/site-functions/_brew-tap-cmd
        share/fish/vendor_completions.d/brew-tap-cmd.fish
      ].map { |path| HOMEBREW_PREFIX/path }
    end

    before do
      setup_tap_files
      setup_git_repo
      setup_completion link: true
      tap.install clone_target: homebrew_foo_tap.path/".git"
    end

    after do
      FileUtils.rm_r(HOMEBREW_PREFIX/"etc") if (HOMEBREW_PREFIX/"etc").exist?
      FileUtils.rm_r(HOMEBREW_PREFIX/"share") if (HOMEBREW_PREFIX/"share").exist?
    end

    it "links the installed files", :aggregate_failures do
      expect(tap).to be_installed
      expect(files).to all(be_a_file)
    end

    it "removes linked files on uninstall", :aggregate_failures do
      tap.uninstall

      expect(tap).not_to be_installed
      expect(files.select(&:exist?)).to be_empty
      expect(HOMEBREW_PREFIX/"share/man/man1").not_to exist
    end
  end

  describe "#ensure_installed!" do
    it "tries to install a tap that is not installed" do
      expect { described_class.fetch("caskroom", "cask").ensure_installed! }
        .to raise_error(SystemExit)
        .and output(%r{caskroom/cask was moved\. Tap homebrew/cask instead\.}).to_stderr
    end
  end

  describe "#worktree_source_tap_path_for" do
    it "returns nil when no worktree of the repository holds the tap" do
      repository = mktmpdir
      (repository/".git").write "gitdir: #{mktmpdir}/.git/modules/brew\n"
      allow(Utils).to receive(:popen_read).with("git", "-C", repository, "worktree", "list", "--porcelain")
                                          .and_return("worktree #{repository}\nHEAD 0000\n")

      expect(homebrew_foo_tap.worktree_source_tap_path_for(path: repository)).to be_nil
    end
  end

  def install_completion_tap(owner, link:)
    setup_tap_files
    setup_git_repo
    setup_completion(link:)
    tap = described_class.fetch(owner, "baz")
    tap.install clone_target: homebrew_foo_tap.path/".git"
    tap
  end

  context "with completions enabled for a non-official tap" do
    let!(:test_tap) { install_completion_tap("NotHomebrew", link: true) }

    before do
      (HOMEBREW_PREFIX/"share/man/man1/brew-tap-cmd.1").delete
      (HOMEBREW_PREFIX/"etc/bash_completion.d/brew-tap-cmd").delete
      (HOMEBREW_PREFIX/"share/zsh/site-functions/_brew-tap-cmd").delete
      (HOMEBREW_PREFIX/"share/fish/vendor_completions.d/brew-tap-cmd.fish").delete
    end

    after do
      test_tap.uninstall if test_tap&.installed?
      FileUtils.rm_r(HOMEBREW_PREFIX/"etc") if (HOMEBREW_PREFIX/"etc").exist?
      FileUtils.rm_r(HOMEBREW_PREFIX/"share") if (HOMEBREW_PREFIX/"share").exist?
    end

    specify "links completions and manpages" do
      test_tap.link_completions_and_manpages
      expect([
        HOMEBREW_PREFIX/"share/man/man1/brew-tap-cmd.1",
        HOMEBREW_PREFIX/"etc/bash_completion.d/brew-tap-cmd",
        HOMEBREW_PREFIX/"share/zsh/site-functions/_brew-tap-cmd",
        HOMEBREW_PREFIX/"share/fish/vendor_completions.d/brew-tap-cmd.fish",
      ]).to all(be_a_file)
      test_tap.uninstall
    end
  end

  context "with completions disabled for a non-official tap" do
    let!(:test_tap) { install_completion_tap("NotHomebrew", link: false) }

    before do
      (HOMEBREW_PREFIX/"share/man/man1/brew-tap-cmd.1").delete
      test_tap.link_completions_and_manpages
    end

    after do
      test_tap.uninstall if test_tap&.installed?
      FileUtils.rm_r(HOMEBREW_PREFIX/"etc") if (HOMEBREW_PREFIX/"etc").exist?
      FileUtils.rm_r(HOMEBREW_PREFIX/"share") if (HOMEBREW_PREFIX/"share").exist?
    end

    specify "handles completions and manpages", :aggregate_failures do
      expect(HOMEBREW_PREFIX/"share/man/man1/brew-tap-cmd.1").to be_a_file
      expect(HOMEBREW_PREFIX/"etc/bash_completion.d/brew-tap-cmd").not_to be_a_file
      expect(HOMEBREW_PREFIX/"share/zsh/site-functions/_brew-tap-cmd").not_to be_a_file
      expect(HOMEBREW_PREFIX/"share/fish/vendor_completions.d/brew-tap-cmd.fish").not_to be_a_file
      test_tap.uninstall
    end
  end

  context "when completions are enabled for an official tap" do
    let(:test_tap) { install_completion_tap("Homebrew", link: false) }

    before do
      system "git", "-C", test_tap.path.to_s, "remote", "set-url", "origin", test_tap.default_remote
      test_tap.link_completions_and_manpages
      (HOMEBREW_PREFIX/"share/man/man1/brew-tap-cmd.1").delete
      (HOMEBREW_PREFIX/"etc/bash_completion.d/brew-tap-cmd").delete
      (HOMEBREW_PREFIX/"share/zsh/site-functions/_brew-tap-cmd").delete
      (HOMEBREW_PREFIX/"share/fish/vendor_completions.d/brew-tap-cmd.fish").delete
      test_tap.link_completions_and_manpages
    end

    after do
      FileUtils.rm_r(HOMEBREW_PREFIX/"etc") if (HOMEBREW_PREFIX/"etc").exist?
      FileUtils.rm_r(HOMEBREW_PREFIX/"share") if (HOMEBREW_PREFIX/"share").exist?
    end

    specify "links completions and manpages" do
      expect([
        HOMEBREW_PREFIX/"share/man/man1/brew-tap-cmd.1",
        HOMEBREW_PREFIX/"etc/bash_completion.d/brew-tap-cmd",
        HOMEBREW_PREFIX/"share/zsh/site-functions/_brew-tap-cmd",
        HOMEBREW_PREFIX/"share/fish/vendor_completions.d/brew-tap-cmd.fish",
      ]).to all(be_a_file)
      test_tap.uninstall
    end
  end

  describe "tap configuration" do
    before { setup_git_repo }

    specify "#config", :aggregate_failures do
      expect(homebrew_foo_tap.config[:foo]).to be_nil
      homebrew_foo_tap.config[:foo] = true
      expect(homebrew_foo_tap.config[:foo]).to be true
      homebrew_foo_tap.config.delete(:foo)
      expect(homebrew_foo_tap.config[:foo]).to be_nil
    end

    specify "#config stores a false value" do
      homebrew_foo_tap.config[:foo] = false

      expect(homebrew_foo_tap.config[:foo]).to be false
    end
  end

  describe ".each" do
    it "returns an enumerator if no block is passed" do
      expect(described_class.each).to be_an_instance_of(Enumerator)
    end

    context "when the core tap is not installed" do
      around do |example|
        FileUtils.rm_rf CoreTap.instance.path
        example.run
      ensure
        (CoreTap.instance.path/"Formula").mkpath
      end

      it "includes the core tap with the api" do
        expect(described_class.to_a).to include(CoreTap.instance)
      end

      it "omits the core tap without the api", :no_api do
        expect(described_class.to_a).not_to include(CoreTap.instance)
      end
    end
  end

  describe ".installed" do
    after do
      FileUtils.rm_rf [
        HOMEBREW_TAP_DIRECTORY/".claude",
        HOMEBREW_TAP_DIRECTORY/"homebrew/.claude",
        HOMEBREW_TAP_DIRECTORY/"homebrew/not-a-tap",
        HOMEBREW_TAP_DIRECTORY/"linked-tap",
        HOMEBREW_TAP_DIRECTORY/"linked-user",
        HOMEBREW_TAP_DIRECTORY/"loop",
        HOMEBREW_TAP_DIRECTORY/"str4d.xyz",
      ]
    end

    it "includes only installed taps" do
      (HOMEBREW_TAP_DIRECTORY/"homebrew/not-a-tap").write "not a directory"

      expect(described_class.installed)
        .to contain_exactly(CoreTap.instance, described_class.fetch("homebrew/foo"))
    end

    it "ignores hidden directories at either level" do
      %w[.claude/.cc-writes .claude/homebrew-foo homebrew/.claude].each do |directory|
        (HOMEBREW_TAP_DIRECTORY/directory).mkpath
      end

      expect(described_class.installed)
        .to contain_exactly(CoreTap.instance, described_class.fetch("homebrew/foo"))
    end

    it "includes taps with dots in their names" do
      tap = described_class.fetch("str4d.xyz", "some.tap")
      tap.path.mkpath

      expect(described_class.installed).to include(tap)
    end

    it "ignores symlink loops in user directories" do
      ln_s "loop", HOMEBREW_TAP_DIRECTORY/"loop"

      expect(described_class.installed)
        .to contain_exactly(CoreTap.instance, described_class.fetch("homebrew/foo"))
    end

    it "includes symlinked taps" do
      ln_s "homebrew", HOMEBREW_TAP_DIRECTORY/"linked-user"
      (HOMEBREW_TAP_DIRECTORY/"linked-tap").mkpath
      ln_s path, HOMEBREW_TAP_DIRECTORY/"linked-tap/homebrew-foo"

      expect(described_class.installed)
        .to include(described_class.fetch("linked-user/foo"), described_class.fetch("linked-tap/foo"))
    end
  end

  describe ".all" do
    it "includes the core and cask taps by default" do
      expect(described_class.all).to contain_exactly(
        CoreTap.instance,
        CoreCaskTap.instance,
        described_class.fetch("homebrew/foo"),
      )
    end
  end

  describe "#attestations_required?" do
    test_each_hash({ "says so"           => ['{ "required": true }', true],
                     "says they are not" => ['{ "required": false }', false],
                     "is a list"         => ["[]", false],
                     "is null"           => ["null", false],
                     "is not JSON"       => ['{ "required": true', false],
                     "has no such file"  => [nil, false] }) do |file, (contents, required)|
      it "is #{required} for a tap whose `attestations.json` #{file}" do
        homebrew_foo_tap.path.mkpath
        (homebrew_foo_tap.path/Tap::HOMEBREW_TAP_ATTESTATIONS_FILE).write(contents) if contents

        expect(homebrew_foo_tap.attestations_required?).to be(required)
      end
    end
  end

  describe "#formula_renames" do
    it "returns the formula_renames hash" do
      setup_tap_files

      expected_result = { "oldname" => "foo" }
      expect(homebrew_foo_tap.formula_renames).to eq expected_result
    end
  end

  describe "#tap_migrations" do
    it "returns the tap_migrations hash" do
      setup_tap_files

      expected_result = { "removed-formula" => "homebrew/foo" }
      expect(homebrew_foo_tap.tap_migrations).to eq expected_result
    end
  end

  describe "tap migration renames" do
    before do
      (path/"tap_migrations.json").write <<~JSON
        {
          "adobe-air-sdk": "homebrew/cask",
          "app-engine-go-32": "homebrew/cask/google-cloud-sdk",
          "app-engine-go-64": "homebrew/cask/google-cloud-sdk",
          "gimp": "homebrew/cask",
          "horndis": "homebrew/cask",
          "inkscape": "homebrew/cask",
          "schismtracker": "homebrew/cask/schism-tracker"
        }
      JSON
    end

    describe "#reverse_tap_migration_renames" do
      it "returns the expected hash" do
        expect(homebrew_foo_tap.reverse_tap_migrations_renames).to eq({
          "homebrew/cask/google-cloud-sdk" => %w[app-engine-go-32 app-engine-go-64],
          "homebrew/cask/schism-tracker"   => %w[schismtracker],
        })
      end
    end

    shared_context "for .tap_migration_oldnames" do
      let(:cask_tap) { CoreCaskTap.instance }
    end

    describe ".tap_migration_oldnames" do
      include_context "for .tap_migration_oldnames"

      it "returns expected renames", :no_api do
        [
          [cask_tap, "gimp", []],
          [CoreTap.instance, "schism-tracker", []],
          [cask_tap, "schism-tracker", %w[schismtracker]],
          [cask_tap, "google-cloud-sdk", %w[app-engine-go-32 app-engine-go-64]],
        ].each do |tap, name, result|
          expect(described_class.tap_migration_oldnames(tap, name)).to eq(result)
        end
      end
    end

    describe ".tap_migration_oldnames with an installed formula" do
      include_context "for .tap_migration_oldnames"

      before do
        rack = HOMEBREW_CELLAR/"schismtracker/1.0"
        rack.mkpath
        tab = Tab.empty
        tab.source["tap"] = "homebrew/unrelated"
        allow(Tab).to receive(:for_keg).with(rack).and_return(tab)
      end

      it "checks its provider before accepting a migration" do
        expect(described_class.tap_migration_oldnames(cask_tap, "schism-tracker")).to be_empty
      end
    end
  end

  describe "#audit_exceptions" do
    it "returns the audit_exceptions hash" do
      setup_tap_files

      expected_result = {
        formula_list: ["foo", "bar"],
        formula_hash: { "foo" => "foo1", "bar" => "bar1" },
      }
      expect(homebrew_foo_tap.audit_exceptions).to eq expected_result
    end
  end

  describe "#style_exceptions" do
    it "returns the style_exceptions hash" do
      setup_tap_files

      expected_result = {
        formula_list: ["foo", "bar"],
        formula_hash: { "foo" => "foo1", "bar" => "bar1" },
      }
      expect(homebrew_foo_tap.style_exceptions).to eq expected_result
    end
  end

  describe "#audit_exceptions with unreadable lists" do
    it "warns about invalid JSON and skips lists it cannot read", :aggregate_failures do
      (path/"audit_exceptions/invalid.json").write("{")
      ln_s "missing.json", path/"audit_exceptions/dangling.json"
      (path/"audit_exceptions/valid.json").write('["foo"]')

      expect { expect(homebrew_foo_tap.audit_exceptions).to eq({ valid: ["foo"] }) }
        .to output(/invalid\.json contains invalid JSON/).to_stderr
    end
  end

  describe "#audit_exception" do
    it "looks a formula up in a hash of exceptions", :aggregate_failures do
      (path/"audit_exceptions/pins.json").write('{ "foo": "1.0", "bar": ["2.0", "3.0"] }')

      expect(homebrew_foo_tap.audit_exception(:pins, "foo")).to eq("1.0")
      expect(homebrew_foo_tap.audit_exception(:pins, "foo", "2.0")).to be(false)
      expect(homebrew_foo_tap.audit_exception(:pins, "bar", "3.0")).to be(true)
    end
  end

  describe "#autobump" do
    it "reads the autobump list of a tap that is not in the API" do
      (path/".github").mkpath
      (path/".github/autobump.txt").write("foo\nbar\n")

      expect(homebrew_foo_tap.autobump).to eq(%w[foo bar])
    end

    it "is empty for a tap without an autobump list" do
      expect(homebrew_foo_tap.autobump).to eq([])
    end
  end

  describe "#synced_versions_formulae" do
    it "reads the groups of formulae whose versions are kept in sync" do
      (path/"synced_versions_formulae.json").write('[["foo", "bar"]]')

      expect(homebrew_foo_tap.synced_versions_formulae).to eq([%w[foo bar]])
    end
  end

  describe "#formula_file?" do
    it "matches files from Formula/", :aggregate_failures do
      tap = described_class.fetch("hard/core")
      FileUtils.mkdir_p(tap.path/"Formula")

      %w[
        kvazaar.rb
        Casks/kvazaar.rb
        Casks/k/kvazaar.rb
        Formula/kvazaar.sh
        HomebrewFormula/kvazaar.rb
        HomebrewFormula/k/kvazaar.rb
      ].each do |relative_path|
        expect(tap).not_to have_formula_file(relative_path)
      end

      %w[
        Formula/kvazaar.rb
        Formula/k/kvazaar.rb
      ].each do |relative_path|
        expect(tap).to have_formula_file(relative_path)
      end
    ensure
      FileUtils.rm_rf(tap.path.parent) if tap
    end

    it "matches files from HomebrewFormula/", :aggregate_failures do
      tap = described_class.fetch("hard/core")
      FileUtils.mkdir_p(tap.path/"HomebrewFormula")

      %w[
        kvazaar.rb
        Casks/kvazaar.rb
        Casks/k/kvazaar.rb
        Formula/kvazaar.rb
        Formula/k/kvazaar.rb
        HomebrewFormula/kvazaar.sh
      ].each do |relative_path|
        expect(tap).not_to have_formula_file(relative_path)
      end

      %w[
        HomebrewFormula/kvazaar.rb
        HomebrewFormula/k/kvazaar.rb
      ].each do |relative_path|
        expect(tap).to have_formula_file(relative_path)
      end
    ensure
      FileUtils.rm_rf(tap.path.parent) if tap
    end

    it "matches files from the top-level directory", :aggregate_failures do
      tap = described_class.fetch("hard/core")
      FileUtils.mkdir_p(tap.path)

      %w[
        kvazaar.sh
        Casks/kvazaar.rb
        Casks/k/kvazaar.rb
        Formula/kvazaar.rb
        Formula/k/kvazaar.rb
        HomebrewFormula/kvazaar.rb
        HomebrewFormula/k/kvazaar.rb
      ].each do |relative_path|
        expect(tap).not_to have_formula_file(relative_path)
      end

      expect(tap).to have_formula_file("kvazaar.rb")
    ensure
      FileUtils.rm_rf(tap.path.parent) if tap
    end
  end

  describe "#cask_file?" do
    it "matches files from Casks/", :aggregate_failures do
      tap = described_class.fetch("hard/core")

      %w[
        kvazaar.rb
        Casks/kvazaar.sh
        Formula/kvazaar.rb
        Formula/k/kvazaar.rb
        HomebrewFormula/kvazaar.rb
        HomebrewFormula/k/kvazaar.rb
      ].each do |relative_path|
        expect(tap).not_to have_cask_file(relative_path)
      end

      %w[
        Casks/kvazaar.rb
        Casks/k/kvazaar.rb
      ].each do |relative_path|
        expect(tap).to have_cask_file(relative_path)
      end
    end
  end

  describe CoreTap do
    subject(:core_tap) { described_class.instance }

    specify "attributes", :aggregate_failures do
      expect(core_tap.user).to eq("Homebrew")
      expect(core_tap.repository).to eq("core")
      expect(core_tap.name).to eq("homebrew/core")
      expect(core_tap.command_files).to eq([])
      expect(core_tap).to be_installed
      expect(core_tap).to be_official
      expect(core_tap).to be_a_core_tap
    end

    specify "forbidden operations", :no_api do
      expect { core_tap.uninstall }.to raise_error(RuntimeError)
    end

    specify "#uninstall is not forbidden when using the API" do
      allow(Homebrew::EnvConfig).to receive(:no_install_from_api?).and_return(false)
      FileUtils.rm_rf core_tap.path

      expect { core_tap.uninstall }.to raise_error(TapUnavailableError)
    ensure
      (core_tap.path/"Formula").mkpath
    end

    describe "#linuxbrew_core?", :no_api do
      it "is true only for the former Linuxbrew core repository", :aggregate_failures do
        expect(core_tap.linuxbrew_core?).to be(false)

        allow(core_tap).to receive(:remote_repository).and_return("Linuxbrew/homebrew-core")
        expect(core_tap.linuxbrew_core?).to be(true)
      end
    end

    specify "#autobump reads public formula API metadata", :aggregate_failures do
      core_tap.remove_instance_variable(:@autobump) if core_tap.instance_variable_defined?(:@autobump)
      expect(Homebrew::API::Internal).not_to receive(:formula_hashes)
      allow(Homebrew::API::Formula).to receive(:all_formulae).and_return({
        "autobumped"         => { "autobump" => true, "skip_livecheck" => false },
        "disabled"           => { "autobump" => true, "disabled" => true },
        "partially-disabled" => {
          "autobump"   => true, "disabled" => true,
          "variations" => {
            "arm64_tahoe"  => { "conflicts_with" => ["skipped"] },
            "x86_64_linux" => { "disabled" => false },
          }
        },
        "skipped"            => { "autobump" => true, "skip_livecheck" => true },
        "variations"         => {
          "autobump"   => true, "skip_livecheck" => false, "disabled" => false,
          "variations" => {
            "arm64_tahoe"  => { "dependencies" => ["autobumped"] },
            "x86_64_linux" => { "dependencies" => ["skipped"] },
          }
        },
      })

      expect(core_tap.autobump).to eq(["autobumped", "partially-disabled", "variations"])
    end

    describe "#autobump" do
      let(:cask_tap) { CoreCaskTap.instance }

      specify "reads public cask API metadata", :aggregate_failures do
        cask_tap.remove_instance_variable(:@autobump) if cask_tap.instance_variable_defined?(:@autobump)
        expect(Homebrew::API::Formula).not_to receive(:all_formulae)
        expect(Homebrew::API::Internal).not_to receive(:cask_hashes)
        allow(Homebrew::API::Cask).to receive(:all_casks).and_return({
          "autobumped"         => { "autobump" => true, "skip_livecheck" => false },
          "disabled"           => { "autobump" => true, "disabled" => true },
          "partially-disabled" => {
            "autobump"   => true, "disabled" => true,
            "variations" => {
              "tahoe"        => { "conflicts_with" => ["skipped"] },
              "x86_64_linux" => { "disabled" => false },
            }
          },
          "skipped"            => { "autobump" => true, "skip_livecheck" => true },
          "variations"         => {
            "autobump"   => true, "skip_livecheck" => false, "disabled" => false,
            "url"        => "https://brew.sh/aarch64.dmg", "sha256" => "abc",
            "variations" => {
              "tahoe"        => { "url" => "https://brew.sh/x86_64.dmg", "sha256" => "def" },
              "x86_64_linux" => { "sha256" => nil },
            }
          },
        })

        expect(cask_tap.autobump).to eq(["autobumped", "partially-disabled", "variations"])
      end
    end

    describe "tap files" do
      let(:test_formula_file) { core_tap.formula_dir/"foo.rb" }

      let(:formula_list_file_contents) { { "foo" => "foo1", "bar" => "bar1" } }

      before do
        path = HOMEBREW_TAP_DIRECTORY/"homebrew/homebrew-core"
        test_formula_file
        core_tap.formula_dir.mkpath
        test_formula_file.write <<~RUBY
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tar.gz"
          end
        RUBY

        formula_list_file_json = '{ "foo": "foo1", "bar": "bar1" }'
        formula_list_file_contents
        %w[
          formula_renames.json
          tap_migrations.json
          audit_exceptions/formula_list.json
          style_exceptions/formula_hash.json
        ].each do |file|
          (path/file).dirname.mkpath
          (path/file).write formula_list_file_json
        end
      end

      specify "files", :no_api do
        alias_file = core_tap.alias_dir/"bar"
        alias_file.parent.mkpath
        ln_s test_formula_file, alias_file

        expect(core_tap).to have_attributes(
          formula_files:       eq([test_formula_file]),
          formula_names:       eq(["foo"]),
          alias_files:         eq([alias_file]),
          aliases:             eq(["bar"]),
          alias_table:         eq({ "bar" => "foo" }),
          alias_reverse_table: eq({ "foo" => ["bar"] }),
          formula_renames:     eq(formula_list_file_contents),
          tap_migrations:      eq(formula_list_file_contents),
          audit_exceptions:    eq({ formula_list: formula_list_file_contents }),
          style_exceptions:    eq({ formula_hash: formula_list_file_contents }),
        )
      end
    end
  end

  describe CoreCaskTap do
    subject(:cask_tap) { described_class.instance }

    describe "#ensure_installed!", :no_api do
      before do
        # Refuse the installation before it can reach the network.
        ENV["HOMEBREW_FORBIDDEN_TAPS"] = "homebrew/cask"
        allow(SystemCommand).to receive(:run!).and_raise("unexpected Git command")
      end

      it "tries to install the tap when the API is not used" do
        expect { cask_tap.ensure_installed! }
          .to raise_error(SystemExit)
          .and output(%r{installation of the Homebrew/homebrew-cask was requested}).to_stderr
      end

      it "leaves the tap alone when the API was only disabled automatically" do
        ENV["HOMEBREW_AUTOMATICALLY_SET_NO_INSTALL_FROM_API"] = "1"

        expect { cask_tap.ensure_installed! }.not_to raise_error
      end
    end

    describe "#should_report_analytics?" do
      it "is true when using the API" do
        allow(Homebrew::EnvConfig).to receive(:no_install_from_api?).and_return(false)

        expect(cask_tap.should_report_analytics?).to be(true)
      end

      it "is false for a tap that is not installed when not using the API", :no_api do
        expect(cask_tap.should_report_analytics?).to be(false)
      end
    end
  end

  describe "#repository_var_suffix" do
    it "returns the core tap suffix" do
      expect(CoreTap.instance.repository_var_suffix).to eq "_HOMEBREW_HOMEBREW_CORE"
    end

    test_each([
      ["tap-with-dashes", "_MY_HOMEBREW_TAP_WITH_DASHES"],
      ["tap-with-@-symbol", "_MY_HOMEBREW_TAP_WITH___SYMBOL"],
    ]) do |name, suffix|
      it "replaces punctuation in #{name} with underscores" do
        expect(described_class.fetch("my", name).repository_var_suffix).to eq(suffix)
      end
    end
  end

  describe "::with_formula_name" do
    it "returns the tap and formula name when given a full name" do
      expect(described_class.with_formula_name("homebrew/core/gcc")).to eq [CoreTap.instance, "gcc"]
    end

    it "returns nil when given a relative path" do
      expect(described_class.with_formula_name("./Formula/gcc.rb")).to be_nil
    end
  end

  describe "::with_cask_token" do
    it "returns the tap and cask token when given a full token" do
      expect(described_class.with_cask_token("homebrew/cask/alfred")).to eq [CoreCaskTap.instance, "alfred"]
    end

    it "returns nil when given a relative path" do
      expect(described_class.with_cask_token("./Casks/alfred.rb")).to be_nil
    end
  end
end
