# typed: strict
# frozen_string_literal: true

require "diagnostic"

RSpec.describe Homebrew::Diagnostic::Checks do
  subject(:checks) { described_class.new }

  sig { params(repository: GitRepository).void }
  def stub_brew_repository(repository)
    allow(GitRepository).to receive(:new).and_call_original
    allow(GitRepository).to receive(:new).with(HOMEBREW_REPOSITORY).and_return(repository)
  end

  sig { params(path: Pathname).void }
  def git_init(path)
    system (HOMEBREW_SHIMS_PATH/"shared/git").to_s, "-C", path.to_s, "init", "--quiet"
  end

  describe "#examine_git_origin" do
    it "explains how to add a missing origin remote" do
      repository = GitRepository.new(mktmpdir)
      git_init(repository.pathname)

      expect(checks.examine_git_origin(repository, "https://github.com/Homebrew/brew")&.to_s).to eq <<~EOS.rstrip
        Missing https://github.com/Homebrew/brew git origin remote.

        Without a correctly configured origin, Homebrew won't update properly.

        You can solve this by adding the remote:
          git -C "#{repository}" remote add origin https://github.com/Homebrew/brew
      EOS
    end
  end

  describe "#broken_tap" do
    sig { returns(String) }
    def brew_head = "1111111111111111111111111111111111111111"

    sig { params(remote: T.nilable(String), git_head: T.nilable(String)).returns(Tap) }
    def tap_with(remote:, git_head:)
      instance_double(Tap, name: "user/repo", full_name: "user/homebrew-repo",
                           path: HOMEBREW_TAP_DIRECTORY/"user/homebrew-repo", remote:, git_head:)
    end

    before do
      allow(Utils::Git).to receive(:available?).and_return(true)
      stub_brew_repository(instance_double(GitRepository, git_repository?: true, head_ref: brew_head))
    end

    it "explains how to tap again a tap without a remote" do
      expect(checks.broken_tap(tap_with(remote: nil, git_head: nil))&.to_s).to eq <<~EOS.rstrip
        user/homebrew-repo was not tapped properly.
        You can solve this by tapping again:
          rm -rf "#{HOMEBREW_TAP_DIRECTORY}/user/homebrew-repo"
          brew tap user/repo
      EOS
    end

    it "reports a tap without a HEAD commit" do
      tap = tap_with(remote: "https://github.com/user/homebrew-repo", git_head: nil)

      expect(checks.broken_tap(tap)&.text).to eq("user/homebrew-repo was not tapped properly.")
    end

    it "reports a tap whose HEAD commit is Homebrew's own" do
      tap = tap_with(remote: "https://github.com/user/homebrew-repo", git_head: brew_head)

      expect(checks.broken_tap(tap)&.remediation&.commands)
        .to eq(["rm -rf \"#{HOMEBREW_TAP_DIRECTORY}/user/homebrew-repo\"", "brew tap user/repo"])
    end

    it "accepts a tap with its own HEAD commit" do
      tap = tap_with(remote:   "https://github.com/user/homebrew-repo",
                     git_head: "2222222222222222222222222222222222222222")

      expect(checks.broken_tap(tap)).to be_nil
    end
  end

  describe "#check_git_version" do
    before do
      ENV["HOMEBREW_MINIMUM_GIT_VERSION"] = "2.7.0"
      allow(Utils::Git).to receive_messages(available?: true, version: Version.new("2.6.4"))
    end

    test_each_hash({ "install" => false, "upgrade" => true }) do |command, installed|
      it "says to #{command} Git when the formula's installed state is #{installed}" do
        allow(Formula).to receive(:[]).with("git")
                                      .and_return(instance_double(Formula, any_version_installed?: installed))

        expect(checks.check_git_version&.to_s).to eq <<~EOS.rstrip
          An outdated version (2.6.4) of Git was detected in your PATH.
          Git 2.7.0 or newer is required for Homebrew.

          Please upgrade:
            brew #{command} git
        EOS
      end
    end
  end

  describe "#check_for_git" do
    it "says to install Git when it is unavailable" do
      allow(Utils::Git).to receive(:available?).and_return(false)

      expect(checks.check_for_git).to have_attributes(
        text:        start_with("Git could not be found in your PATH."),
        remediation: have_attributes(commands: ["brew install git"]),
      )
    end
  end

  describe "#check_git_newline_settings" do
    it "says to stop Git converting line endings" do
      gitconfig = mktmpdir/"gitconfig"
      gitconfig.write("[core]\nautocrlf = true\n")
      ENV["GIT_CONFIG_NOSYSTEM"] = "1"
      ENV["GIT_CONFIG_GLOBAL"] = gitconfig.to_s

      expect(checks.check_git_newline_settings&.to_s).to eq <<~EOS.rstrip
        Suspicious Git newline settings found.

        The detected Git newline settings will cause checkout problems:
          core.autocrlf = true

        If you are not routinely dealing with Windows-based projects,
        consider removing these by running:
          git config --global core.autocrlf input
      EOS
    end
  end

  describe "#check_coretap_integrity" do
    before do
      allow(CoreTap.instance).to receive(:installed?).and_return(false)
      allow(Utils::Git).to receive(:available?).and_return(false)
    end

    it "does not install the core tap when formulae are installed from the API" do
      ENV.delete("HOMEBREW_NO_INSTALL_FROM_API")
      expect(CoreTap.instance).not_to receive(:ensure_installed!)

      checks.check_coretap_integrity
    end

    it "installs a missing core tap when formulae are not installed from the API", :no_api do
      expect(CoreTap.instance).to receive(:ensure_installed!)

      checks.check_coretap_integrity
    end
  end

  describe "#check_casktap_integrity" do
    before do
      cask_tap = CoreCaskTap.instance
      cask_tap.path.mkpath
      git_init(cask_tap.path)
    end

    it "reports a cask tap without an origin remote" do
      expect(checks.check_casktap_integrity&.text)
        .to start_with("Missing https://github.com/Homebrew/homebrew-cask git origin remote.")
    end
  end

  describe "#check_tap_git_branch" do
    sig { params(name: String, official: T::Boolean, branch: String, origin_branch: String).returns(Tap) }
    def tap_on(name:, official:, branch:, origin_branch:)
      git_repository = instance_double(GitRepository, branch_name: branch, origin_branch_name: origin_branch,
                                                      default_origin_branch?: branch == origin_branch)
      instance_double(Tap, name:, official?: official, git_repository:)
    end

    sig { returns(Tap) }
    def official_tap_on_master = tap_on(name: "homebrew/foo", official: true, branch: "master", origin_branch: "main")

    sig { returns(Tap) }
    def tap_off_default_branch = tap_on(name: "user/repo", official: false, branch: "topic", origin_branch: "main")

    before do
      ENV.delete("CI")
      allow(Utils::Git).to receive(:available?).and_return(true)
    end

    it "lists Homebrew and official taps on the deprecated master branch" do
      stub_brew_repository(instance_double(GitRepository, branch_name: "master"))
      allow(Tap).to receive(:installed).and_return([official_tap_on_master])

      expect(checks.check_tap_git_branch&.to_s).to end_with <<~EOS.rstrip
        Run `brew update` to migrate to "main":

          Homebrew/brew
          homebrew/foo
      EOS
    end

    it "explains how to check out the default branch of other taps" do
      stub_brew_repository(instance_double(GitRepository, branch_name: "main"))
      allow(Tap).to receive(:installed).and_return([tap_off_default_branch])

      expect(checks.check_tap_git_branch&.to_s).to eq <<~EOS.rstrip
        Some taps are not on the default git origin branch and may not receive updates.

        If this is a surprise to you, check out the default branch with:
          git -C $(brew --repo user/repo) checkout main
      EOS
    end

    it "separates the two warnings with a blank line" do
      stub_brew_repository(instance_double(GitRepository, branch_name: "main"))
      allow(Tap).to receive(:installed).and_return([official_tap_on_master, tap_off_default_branch])

      expect(checks.check_tap_git_branch&.text)
        .to include("  homebrew/foo\n\nSome taps are not on the default git origin branch")
    end

    it "accepts repositories on their default branches" do
      stub_brew_repository(instance_double(GitRepository, branch_name: "main"))
      allow(Tap).to receive(:installed)
        .and_return([tap_on(name: "user/repo", official: false, branch: "main", origin_branch: "main")])

      expect(checks.check_tap_git_branch).to be_nil
    end
  end
end
