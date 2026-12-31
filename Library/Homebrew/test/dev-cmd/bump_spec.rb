# typed: true
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "bump_version_parser"
require "dev-cmd/bump"

RSpec.describe Homebrew::DevCmd::Bump do
  sig { returns(Homebrew::DevCmd::Bump) }
  subject(:bump) { described_class.new(["test"]) }

  sig { returns(Formula) }
  let(:f_basic) do
    formula("basic_formula") do
      T.bind(self, T.class_of(Formula))
      desc "Basic formula"
      url "https://brew.sh/test-1.2.3.tgz"
    end
  end

  let(:c_basic) do
    Cask::CaskLoader.from_content(+<<-RUBY)
      cask "basic_cask" do
        version "1.2.3"

        name "Basic Cask"
        desc "Basic cask"
      end
    RUBY
  end

  it_behaves_like "parseable arguments"

  def npm_version_info(latest)
    {
      latest:,
      meta:   {
        strategy: "Npm",
        url:      {
          strategy: "https://registry.npmjs.org/example-package/latest",
        },
      },
    }
  end

  def stub_npm_registry(release_dates)
    content = { "time" => release_dates.merge("created" => "2026-02-01T00:00:00.000Z") }.to_json
    allow(Utils::Curl).to receive(:curl_supports_fail_with_body?).and_return(true)
    allow(Utils::Curl).to receive(:curl_output)
      .with(
        "--no-fail",
        "--fail-with-body",
        "--compressed",
        "--location",
        "--max-redirs",
        "5",
        "--silent",
        "https://registry.npmjs.org/example-package",
        connect_timeout: 15,
        max_time:        55,
        retries:         0,
        timeout:         60,
      )
      .and_return([content, "", instance_double(Process::Status, success?: true)])
  end

  it "accepts only one publication phase at a time" do
    expect { described_class.new(["--prepare-prs=bumps.json", "--sign-pr"]) }
      .to raise_error(Homebrew::CLI::OptionConflictError)
  end

  it "requires a package type when writing pull request proposals" do
    expect { described_class.new(["--write-pr-to=#{mktmpdir}"]).run }
      .to raise_error(UsageError, /`--write-pr-to` requires `--formula` or `--cask`/)
  end

  context "when another formula fails" do
    let(:dir) { mktmpdir }

    before do
      (dir/"event").write("{}")
      ENV["GITHUB_EVENT_PATH"] = (dir/"event").to_s
      ENV["GITHUB_OUTPUT"] = (dir/"output").to_s
      allow(Homebrew::Bump).to receive(:system)
        .with(HOMEBREW_BREW_FILE, "bump", "--formulae", "--bump-synced", start_with("--write-pr-to="),
              "--auto", "--tap=homebrew/core") do |_, _, _, _, flag|
        (Pathname(flag.delete_prefix("--write-pr-to="))/"testball.json").write('{"version":"2.0"}')
        false
      end
      described_class.new(["--prepare-prs=#{dir}/bumps.json"]).run
    end

    it "collects completed scheduled bumps" do
      expect([(dir/"output").read.chomp, JSON.parse((dir/"bumps.json").read), Homebrew.failed?])
        .to eq(['formulae=["testball"]', { "testball" => { "version" => "2.0" } }, true])
    end
  end

  context "with pull request proposals" do
    let(:downloads) { HOMEBREW_CACHE/"downloads" }

    before do
      downloads.mkpath
      FileUtils.touch downloads/"existing"
      command = described_class.new(["--formula", "--installed", "--write-pr-to=#{mktmpdir}"])
      allow(Formula).to receive(:installed).and_return([f_basic])
      allow(CoreTap.instance).to receive(:allow_bump?).and_return(true)
      allow(command).to receive(:retrieve_and_display_info_and_open_pr) { FileUtils.touch downloads/"bumped" }
      command.run
    end

    it "removes downloads made while writing the proposals" do
      expect(downloads.children).to eq([downloads/"existing"])
    end
  end

  def commit_tap_files(tap)
    tap.path.cd do
      system("git", "init", "--initial-branch=main", exception: true)
      system("git", "config", "user.name", "Homebrew Tests", exception: true)
      system("git", "config", "user.email", "tests@brew.sh", exception: true)
      system("git", "add", ".", exception: true)
      system("git", "commit", "-m", "Initial", exception: true)
      system("git", "update-ref", "refs/remotes/origin/HEAD", "HEAD", exception: true)
    end
  end

  def setup_bump_event(tap, directory, **inputs)
    event = directory/"event.json"
    event.write(JSON.generate(inputs:))
    ENV["GITHUB_EVENT_PATH"] = event.to_s
    ENV["GITHUB_SHA"] = tap.git_head
    ENV["GITHUB_OUTPUT"] = (directory/"output").to_s
    allow(GitHub::API).to receive(:open_rest).and_return([])
  end

  context "with a prepared formula bump" do
    let(:tap) { CoreTap.instance }
    let(:directory) { mktmpdir }
    let(:versioned) { path.read.sub("1.0", "2.0") }

    def path = tap.new_formula_path("testball")
    def peer = tap.new_formula_path("peer")
    def output_path = directory/"output"
    def pr = { "title" => "testball 2.0", "body" => "One\nTwo" }

    before do
      ENV["HOMEBREW_NO_INSTALL_FROM_API"] = "1"
      path.dirname.mkpath
      path.write("class Testball < Formula\n  url \"https://example.org/testball-1.0.tar.gz\"\nend\n")
      peer.dirname.mkpath
      peer.write(path.read.sub("Testball", "Peer"))
      tap.alias_dir.mkpath
      (tap.alias_dir/"testball@0").make_symlink(peer.relative_path_from(tap.alias_dir))
      (tap.alias_dir/"testball@1").make_symlink(path.relative_path_from(tap.alias_dir))
      commit_tap_files(tap)
      setup_bump_event(tap, directory, formulae: "homebrew/core/testball@1")
    end

    def commit_proposal(version: "2.0", formulae: { testball: versioned })
      proposal = directory/"proposal.json"
      proposal.write(JSON.generate(testball: pr.merge(base: tap.git_head, version:, formulae:)))
      described_class.new(["--commit-pr-from=#{proposal}", "--", "testball"]).run
    end

    it "rejects a mismatched version without changing the branch or alias", :aggregate_failures do
      expect { commit_proposal(version: "3.0") }
        .to raise_error(SystemExit).and output(/Unexpected .*prepared bump for testball/).to_stderr
      expect([tap.git_repository.branch_name, (tap.alias_dir/"testball@1").realpath, output_path.exist?])
        .to eq(["main", path, false])
    end

    context "with synchronised versions" do
      before do
        allow(tap).to receive(:synced_versions_formulae).and_return([%w[testball peer]])
      end

      it "leaves both aliases intact on conflict", :aggregate_failures do
        expect { commit_proposal(formulae: { testball: versioned, peer: peer.read.sub("1.0", "2.0") }) }
          .to raise_error(SystemExit).and output(/Alias testball@2/).to_stderr
        expect([tap.git_repository.branch_name, (tap.alias_dir/"testball@0").realpath,
                (tap.alias_dir/"testball@1").realpath]).to eq(["main", peer, path])
      end

      it "commits the formula and its versioned alias on the local bump branch" do
        commit_proposal
        expect([tap.git_repository.commit_message, path.read, (tap.alias_dir/"testball@2").realpath,
                output_path.read.lines.map(&:chomp)])
          .to eq(["testball 2.0", versioned, path, ["branch=bump-testball-2.0", "pr=#{pr.to_json}"]])
      end
    end
  end

  context "with scheduled cask bumps" do
    let(:dir) { mktmpdir }

    before do
      (dir/"event").write("{}")
      ENV["GITHUB_EVENT_PATH"] = (dir/"event").to_s
      ENV["GITHUB_OUTPUT"] = (dir/"output").to_s
      allow(Homebrew::Bump).to receive(:system)
        .with(HOMEBREW_BREW_FILE, "bump", "--casks", start_with("--write-pr-to="),
              "--auto", "--tap=homebrew/cask") do |_, _, _, flag|
        (Pathname(flag.delete_prefix("--write-pr-to="))/"test-cask.json").write('{"version":"2.0"}')
        true
      end
      described_class.new(["--casks", "--prepare-prs=#{dir}/bumps.json"]).run
    end

    it "collects bumps from the cask tap" do
      expect([(dir/"output").read.chomp, JSON.parse((dir/"bumps.json").read)])
        .to eq(['casks=["test-cask"]', { "test-cask" => { "version" => "2.0" } }])
    end
  end

  context "with requested cask bumps" do
    let(:dir) { mktmpdir }

    before do
      (dir/"event").write(JSON.generate(inputs: { casks: "user/repo/foo bar" }))
      ENV["GITHUB_EVENT_PATH"] = (dir/"event").to_s
    end

    it "collects bumps from the given tap" do
      expect(Homebrew::Bump).to receive(:system)
        .with(HOMEBREW_BREW_FILE, "bump", "--casks", start_with("--write-pr-to="),
              "--", "user/repo/foo", "user/repo/bar")
        .and_return(true)
      described_class.new(["--casks", "--tap=user/repo", "--prepare-prs=#{dir}/bumps.json"]).run
    end
  end

  context "with a prepared cask bump" do
    let(:tap) { CoreCaskTap.instance }
    let(:directory) { mktmpdir }
    let(:updated) { path.read.sub("1.0,10", "1.1,20").sub("a" * 64, "c" * 64) }

    def path = tap.new_cask_path("test-cask")
    def output_path = directory/"output"
    def pr = { "title" => "test-cask 1.1 (arm only)", "body" => "One\nTwo" }

    before do
      ENV["HOMEBREW_NO_INSTALL_FROM_API"] = "1"
      write_test_file(path, <<~RUBY)
        cask "test-cask" do
          on_arm do
            version "1.0,10"
            sha256 "#{"a" * 64}"
          end
          on_intel do
            version "1.0,10"
            sha256 "#{"b" * 64}"
          end

          url "https://brew.sh/test-cask-\#{version.csv.first}.dmg"
        end
      RUBY
      commit_tap_files(tap)
      setup_bump_event(tap, directory, casks: "homebrew/cask/test-cask")
    end

    def commit_proposal(contents: updated, title: pr.fetch("title"))
      proposal = directory/"proposal.json"
      bump = pr.merge("title" => title, base: tap.git_head, version: "1.1,20", casks: { "test-cask" => contents })
      proposal.write(JSON.generate("test-cask" => bump))
      described_class.new(["--casks", "--commit-pr-from=#{proposal}", "--", "test-cask"]).run
    end

    it "rejects unexpected changes without changing the branch", :aggregate_failures do
      expect { commit_proposal(contents: updated.sub("brew.sh", "x.org")) }
        .to raise_error(SystemExit).and output(/Unexpected changes in the prepared bump for test-cask/).to_stderr
      expect([tap.git_repository.branch_name, output_path.exist?]).to eq(["main", false])
    end

    it "rejects an unexpected title" do
      expect { commit_proposal(title: "Merge me") }
        .to raise_error(SystemExit).and output(/Unexpected title in the prepared bump/).to_stderr
    end

    it "leaves a cask that changed after the run started for the next run", :aggregate_failures do
      tap.path.cd do
        path.write(updated.sub("1.1,20", "1.0,15"))
        system("git", "commit", "--all", "--message=Merged during the run", exception: true)
        system("git", "update-ref", "refs/remotes/origin/HEAD", "HEAD", exception: true)
        system("git", "reset", "--hard", "HEAD~1", exception: true)
      end
      expect { commit_proposal }.to output(/for the next run/).to_stderr
      expect([tap.git_repository.branch_name, output_path.exist?]).to eq(["main", false])
    end

    it "commits a prepared cask on the local bump branch" do
      commit_proposal
      expect([tap.git_repository.commit_message, path.read, output_path.read.lines.map(&:chomp)])
        .to eq(["test-cask 1.1 (arm only)", updated, ["branch=bump-test-cask-1.1-20-arm-only", "pr=#{pr.to_json}"]])
    end
  end

  describe "--sign-pr" do
    let(:tap) { CoreTap.instance }
    let(:formula_path) { tap.new_formula_path("testball") }
    let(:github_output) { mktmpdir/"output" }

    def branch = "bump-testball-2.0"

    def git(*args)
      tap.path.cd { system("git", *args, exception: true) }
    end

    def prepare_branch(base)
      ENV["GITHUB_SHA"] = base
      git "switch", "--force-create", branch, base
      formula_path.write(formula_path.read.sub("1.0", "2.0"))
      git "commit", "--all", "--message=testball 2.0"
    end

    def sign
      described_class.new(["--sign-pr"]).run
      github_output.exist? ? github_output.read.lines(chomp: true) : []
    end

    before do
      formula_path.dirname.mkpath
      formula_path.write("class Testball < Formula\n  url \"https://example.org/testball-1.0.tar.gz\"\nend\n")
      remote = mktmpdir/"remote.git"
      git "init", "--initial-branch=main"
      git "config", "user.name", "Homebrew Tests"
      git "config", "user.email", "tests@brew.sh"
      git "add", "."
      git "commit", "--message=Initial"
      git "init", "--bare", remote.to_s
      git "remote", "add", "origin", remote.to_s
      ENV["GITHUB_OUTPUT"] = github_output.to_s
      allow(GitHub::API).to receive(:open_rest).and_return([])
      allow(SystemCommand).to receive(:safe_system).and_call_original
      allow(SystemCommand).to receive(:safe_system)
        .with("git", "rebase", "--force-rebase", "--gpg-sign", anything) do |*args|
          tap.path.cd { system("git", "rebase", "--force-rebase", args.last, exception: true) }
        end
      allow(SystemCommand).to receive(:quiet_system).and_call_original
      allow(SystemCommand).to receive(:quiet_system).with("git", "verify-commit", any_args).and_return(true)
    end

    it "signs a new branch for pushing" do
      prepare_branch(tap.git_repository.head_ref)
      expect(sign).to eq(["push=true"])
    end

    it "reuses a matching push from an earlier attempt of the same run" do
      prepare_branch(tap.git_repository.head_ref)
      git "push", "origin", branch
      expect(sign).to eq([])
    end

    context "when an earlier run pushed the branch from an older base" do
      before do
        prepare_branch(tap.git_repository.head_ref)
        git "push", "origin", branch
        git "switch", "main"
        git "commit", "--allow-empty", "--message=Advance main"
        prepare_branch(tap.git_repository.head_ref)
      end

      it "replaces the branch" do
        expect(sign).to eq(["push=true", "force=true"])
      end

      it "keeps the branch when a pull request uses it" do
        allow(GitHub::API).to receive(:open_rest).and_return([{ "number" => 1 }])
        expect { sign }.to raise_error(SystemExit).and output(/A pull request already uses #{branch}/).to_stderr
      end
    end
  end

  describe "formula and cask", :cask, :integration_test do
    it "prints messages for HEAD-only Formulae and latest Casks" do
      content = <<~RUBY
        desc "HEAD-only test formula"
        homepage "https://brew.sh"
        head "https://github.com/Homebrew/brew.git", branch: "main"
      RUBY
      setup_test_formula("headonly", content)

      expect { brew "bump", "--no-pull-requests", "headonly", "version-latest" }
        .to output(/Formula is HEAD-only.*Cask uses `version :latest`/m).to_stdout
        .and not_to_output.to_stderr
        .and be_a_success
    end
  end

  it "gives an error for `--tap` with official taps" do
    allow(Utils::GemSetup).to receive(:install_bundler_gems!)

    expect { described_class.new(["--tap", "Homebrew/core"]).run }
      .to raise_error(UsageError, /`--tap` requires `--auto` for official taps/)
  end

  describe "::skip_ineligible_package!" do
    let(:f_disabled) do
      formula("disabled_formula") do
        T.bind(self, T.class_of(Formula))
        desc "Disabled formula"
        url "https://brew.sh/test-1.2.3.tgz"

        disable! date: "2020-01-01", because: "Testing"
      end
    end

    it "prints a message for disabled formulae", :aggregate_failures do
      expect { expect(bump.skip_ineligible_package!(f_disabled)).to be(true) }
        .to output(/Formula is disabled so not accepting updates\./).to_stdout
        .and not_to_output.to_stderr
    end

    it "prints a message for HEAD-only formulae", :aggregate_failures do
      f_head_only = formula("head_only_formula") do
        T.bind(self, T.class_of(Formula))
        desc "HEAD-only formula"
        head "https://github.com/Homebrew/brew.git", branch: "main"
      end
      expect { expect(bump.skip_ineligible_package!(f_head_only)).to be(true) }
        .to output(/Formula is HEAD-only so not accepting updates\./).to_stdout
        .and not_to_output.to_stderr
    end

    it "prints a message for disabled casks", :aggregate_failures do
      c_disabled = Cask::CaskLoader.from_content(+<<-RUBY)
        cask "disabled_cask" do
          version "1.2.3"

          name "Disabled Cask"
          desc "Disabled cask"

          disable! date: "2020-01-01", because: "Testing"
        end
      RUBY

      expect { expect(bump.skip_ineligible_package!(c_disabled)).to be(true) }
        .to output(/Cask is disabled so not accepting updates\./).to_stdout
        .and not_to_output.to_stderr
    end

    it "prints a message for casks using `version :latest`", :aggregate_failures do
      c_latest = Cask::CaskLoader.from_content(+<<-RUBY)
        cask "latest_cask" do
          version :latest
          sha256 :no_check

          url "https://brew.sh/test.dmg"
          name "Latest Cask"
          desc "Latest cask"
          homepage "https://brew.sh"
        end
      RUBY

      expect { expect(bump.skip_ineligible_package!(c_latest)).to be(true) }
        .to output(/Cask uses `version :latest` so `brew bump` cannot check it\./).to_stdout
        .and not_to_output.to_stderr
    end

    it "skips casks with no version for the current platform" do
      cask = Homebrew::SimulateSystem.with(os: :linux) do
        Cask::Cask.new("macos-only") do
          on_macos do
            version "1.2.3"
          end
        end
      end

      expect { bump.skip_ineligible_package!(cask) }
        .to output(/Cask has no version for the current platform so `brew bump` cannot check it\./).to_stdout
    end

    it "prints a message for autobumped packages", :aggregate_failures do
      allow(f_basic).to receive(:tap).and_return(instance_double(Tap, allow_bump?: false))

      expect { expect(bump.skip_ineligible_package!(f_basic)).to be(true) }
        .to output(/Formula is autobumped so will have bump PRs opened by BrewTestBot/).to_stdout
        .and not_to_output.to_stderr
    end

    it "doesn't overwrite an existing skip message with the autobump message", :aggregate_failures do
      allow(f_disabled).to receive(:tap).and_return(instance_double(Tap, allow_bump?: false))

      expect { expect(bump.skip_ineligible_package!(f_disabled)).to be(true) }
        .to output(/Formula is disabled so not accepting updates\./).to_stdout
        .and not_to_output.to_stderr
    end

    it "returns false for an eligible package", :aggregate_failures do
      allow(f_basic).to receive(:tap).and_return(instance_double(Tap, allow_bump?: true))

      expect { expect(bump.skip_ineligible_package!(f_basic)).to be(false) }
        .to not_to_output.to_stdout
        .and not_to_output.to_stderr
    end

    it "returns false for a formula disabled only on the current arch", :aggregate_failures do
      path = mktmpdir/"partially_disabled_arch_formula.rb"
      architecture = Hardware::CPU.arm? ? "arm" : "intel"
      path.write <<~RUBY
        class PartiallyDisabledArchFormula < Formula
          desc "Partially disabled (arch) formula"
          url "https://brew.sh/test-1.2.3.tgz"

          on_#{architecture} do
            disable! date: "2020-01-01", because: "Testing"
          end
        end
      RUBY

      f_partially_disabled_arch = Formulary.from_path(path)

      expect { expect(bump.skip_ineligible_package!(f_partially_disabled_arch)).to be(false) }
        .to not_to_output.to_stdout
        .and not_to_output.to_stderr
    end

    it "returns false for a formula disabled only on the current os", :aggregate_failures do
      path = mktmpdir/"partially_disabled_os_formula.rb"
      platform = OS.mac? ? "macos" : "linux"
      path.write <<~RUBY
        class PartiallyDisabledOsFormula < Formula
          desc "Partially disabled (OS) formula"
          url "https://brew.sh/test-1.2.3.tgz"

          on_#{platform} do
            disable! date: "2020-01-01", because: "Testing"
          end
        end
      RUBY

      f_partially_disabled_os = Formulary.from_path(path)

      expect { expect(bump.skip_ineligible_package!(f_partially_disabled_os)).to be(false) }
        .to not_to_output.to_stdout
        .and not_to_output.to_stderr
    end

    it "returns false for a cask disabled only on the current arch", :aggregate_failures do
      architecture = Hardware::CPU.arm? ? "arm" : "intel"
      c_partially_disabled_arch = Cask::CaskLoader.from_content(<<~RUBY)
        cask "partially_disabled_arch_cask" do
          version "1.2.3"

          name "Partially Disabled Arch Cask"
          desc "Partially disabled (arch) cask"

          on_#{architecture} do
            disable! date: "2020-01-01", because: "Testing"
          end
        end
      RUBY

      expect { expect(bump.skip_ineligible_package!(c_partially_disabled_arch)).to be(false) }
        .to not_to_output.to_stdout
        .and not_to_output.to_stderr
    end

    it "returns false for a cask disabled only on the current os", :aggregate_failures do
      platform = OS.mac? ? "macos" : "linux"
      c_partially_disabled_os = Cask::CaskLoader.from_content(<<~RUBY)
        cask "partially_disabled_os_cask" do
          version "1.2.3"

          name "Partially Disabled OS Cask"
          desc "Partially disabled (OS) cask"

          on_#{platform} do
            disable! date: "2020-01-01", because: "Testing"
          end
        end
      RUBY

      expect { expect(bump.skip_ineligible_package!(c_partially_disabled_os)).to be(false) }
        .to not_to_output.to_stdout
        .and not_to_output.to_stderr
    end
  end

  describe "::compare_versions" do
    context "with both general and architecture-specific versions" do
      let(:general_version) { Homebrew::BumpVersionParser.new(general: Version.new("1.2.3")) }

      let(:arm_intel_version) do
        Homebrew::BumpVersionParser.new(
          arm:   Version.new("1.2.3"),
          intel: Version.new("1.2.2"),
        )
      end

      let(:arm_intel_version_higher) do
        Homebrew::BumpVersionParser.new(
          arm:   Version.new("1.2.4"),
          intel: Version.new("1.2.2"),
        )
      end

      it "reports a single version for the formula and cask", :aggregate_failures do
        # Compare the same version types when shared by current/new versions
        expect(bump.compare_versions(general_version, general_version, f_basic))
          .to eq({ multiple_versions: { current: false, new: false }, newer_than_upstream: { general: false } })
        expect(bump.compare_versions(general_version, general_version, c_basic))
          .to eq({ multiple_versions: { current: false, new: false }, newer_than_upstream: { general: false } })
      end

      it "reports separate versions on each architecture", :aggregate_failures do
        expect(bump.compare_versions(arm_intel_version, arm_intel_version, c_basic)).to eq({
          multiple_versions:   { current: true, new: true },
          newer_than_upstream: { arm: false, intel: false },
        })
        # Compare current versions to new version when the current version differs
        # by arch but the new version does not
        expect(bump.compare_versions(arm_intel_version, general_version, c_basic)).to eq({
          multiple_versions:   { current: true, new: false },
          newer_than_upstream: { arm: false, intel: false },
        })
      end

      it "compares a general version to architecture-specific versions", :aggregate_failures do
        # Compare current version to the highest new version when the
        # current version does not differ by arch but the new version does
        expect(bump.compare_versions(general_version, arm_intel_version, c_basic))
          .to eq({ multiple_versions: { current: false, new: true }, newer_than_upstream: { general: false } })
        expect(bump.compare_versions(general_version, arm_intel_version_higher, c_basic))
          .to eq({ multiple_versions: { current: false, new: true }, newer_than_upstream: { general: false } })
      end

      it "recognises architecture-specific versions even if one was skipped" do
        arm_version_intel_skipped = Homebrew::BumpVersionParser.new(
          arm:   Version.new("1.2.3"),
          intel: Cask::DSL::Version.new("skipped"),
        )
        expect(bump.compare_versions(general_version, arm_version_intel_skipped, c_basic))
          .to eq({ multiple_versions: { current: false, new: true }, newer_than_upstream: { general: false } })
      end

      # Message strings are naively parsed as cask versions but this should be
      # reworked so we can easily distinguish messages from real cask versions
      test_each(["skipped", "unable to get versions", "unable to get throttled versions"]) do |message|
        it "reports a single version for #{message}" do
          unavailable = Homebrew::BumpVersionParser.new(general: Cask::DSL::Version.new(message))
          # Default to `false` when the new version is a message rather than a
          # version
          expect(bump.compare_versions(general_version, unavailable, c_basic))
            .to eq({ multiple_versions: { current: false, new: false }, newer_than_upstream: { general: false } })
        end
      end
    end
  end

  describe "::retrieve_and_display_info_and_open_pr" do
    subject(:bump) { described_class.new(["--open-pr", "test"]) }

    before do
      allow(bump).to receive(:retrieve_pull_requests)
      allow(GitHub).to receive(:too_many_open_prs?).and_return(false)
    end

    context "with a resource livecheck error" do
      let!(:command) { described_class.new(["test"]) }

      before do
        resource_version = Homebrew::DevCmd::Bump::ResourceVersionInfo.new(
          name:                "foo",
          current_version:     "1.0",
          latest_version:      nil,
          outdated:            false,
          newer_than_upstream: false,
          error:               "First error\e]0;changed-title\a\n::warning::Second error\n##[warning]Third error",
        )
        version_info = Homebrew::DevCmd::Bump::VersionBumpInfo.new(
          type:                    :formula,
          version_name:            "formula version:",
          current_version:         Homebrew::BumpVersionParser.new(general: Version.new("1.2.3")),
          new_version:             Homebrew::BumpVersionParser.new(general: Version.new("1.2.4")),
          resource_versions:       [resource_version],
          repology_latest:         "not found",
          duplicate_pull_requests: nil,
          open_bump_pull_requests: nil,
        )
        allow(command).to receive(:retrieve_versions_by_arch).and_return(version_info)
        allow(GitHub::Actions).to receive(:env_set?).and_return(true)
      end

      it "shows the error under the resource" do
        expect { command.retrieve_and_display_info_and_open_pr(f_basic, "basic_formula", []) }
          .to output(Regexp.new(<<~'EOS')).to_stdout
            foo: .*unable to get versions.*
            ::stop-commands::(\h{32})
                First error
                ::warning::Second error
                ##\[warning\]Third error
            ::\1::
          EOS
      end
    end

    context "when a cask moves from one version to arch-specific versions" do
      before do
        version_info = Homebrew::DevCmd::Bump::VersionBumpInfo.new(
          type:                    :cask,
          deprecated:              { general: false },
          multiple_versions:       { current: false, new: true },
          version_name:            "cask version:   ",
          current_version:         Homebrew::BumpVersionParser.new(general: Version.new("1.2.3")),
          new_version:             Homebrew::BumpVersionParser.new(arm:   Version.new("1.2.5"),
                                                                   intel: Version.new("1.2.4")),
          repology_latest:         "not found",
          newer_than_upstream:     { general: false },
          duplicate_pull_requests: nil,
          open_bump_pull_requests: nil,
        )
        allow(bump).to receive(:retrieve_versions_by_arch).and_return(version_info)
      end

      let(:system_call) do
        receive(:system).with(
          HOMEBREW_BREW_FILE,
          "bump-cask-pr",
          "basic_cask",
          "--version-arm=1.2.5",
          "--version-intel=1.2.4",
          "--no-browse",
          "--message=Created by `brew bump`",
        ).and_return(true)
      end

      it "passes arch-specific version arguments" do
        expect(bump).to system_call

        bump.retrieve_and_display_info_and_open_pr(c_basic, "basic-cask", [], ambiguous_cask: false)
      end
    end

    context "when an arch-specific cask moves to one version" do
      before do
        version_info = Homebrew::DevCmd::Bump::VersionBumpInfo.new(
          type:                    :cask,
          deprecated:              { arm: false, intel: false },
          multiple_versions:       { current: true, new: false },
          version_name:            "cask version:   ",
          current_version:         Homebrew::BumpVersionParser.new(arm:   Version.new("1.2.3"),
                                                                   intel: Version.new("1.2.2")),
          new_version:             Homebrew::BumpVersionParser.new(general: Version.new("1.2.4")),
          repology_latest:         "not found",
          newer_than_upstream:     { arm: false, intel: false },
          duplicate_pull_requests: nil,
          open_bump_pull_requests: nil,
        )
        allow(bump).to receive(:retrieve_versions_by_arch).and_return(version_info)
      end

      let(:system_call) do
        receive(:system).with(
          HOMEBREW_BREW_FILE,
          "bump-cask-pr",
          "basic_cask",
          "--version-arm=1.2.4",
          "--version-intel=1.2.4",
          "--no-browse",
          "--message=Created by `brew bump`",
        ).and_return(true)
      end

      it "passes arch-specific version arguments" do
        expect(bump).to system_call

        bump.retrieve_and_display_info_and_open_pr(c_basic, "basic-cask", [], ambiguous_cask: false)
      end
    end

    context "with platform-specific versions" do
      before do
        version_info = Homebrew::DevCmd::Bump::VersionBumpInfo.new(
          type:                    :cask,
          deprecated:              { arm: false, intel: false, linux_intel: false },
          multiple_versions:       { current: true, new: true },
          version_name:            "cask version:   ",
          current_version:         Homebrew::BumpVersionParser.new(
            arm:         Version.new("1.0"),
            intel:       Version.new("1.0"),
            linux_intel: Version.new("1.5"),
          ),
          new_version:             Homebrew::BumpVersionParser.new(
            arm:         Version.new("2.0"),
            intel:       Version.new("2.0"),
            linux_intel: Version.new("1.6"),
          ),
          repology_latest:         "not found",
          newer_than_upstream:     { arm: false, intel: false, linux_intel: false },
          duplicate_pull_requests: nil,
          open_bump_pull_requests: nil,
        )
        allow(bump).to receive(:retrieve_versions_by_arch).and_return(version_info)
      end

      let(:system_call) do
        receive(:system).with(
          HOMEBREW_BREW_FILE,
          "bump-cask-pr",
          "basic_cask",
          "--version-arm=2.0",
          "--version-intel=2.0",
          "--version-linux-intel=1.6",
          "--no-browse",
          "--message=Created by `brew bump`",
        ).and_return(true)
      end

      it "passes each version to bump-cask-pr" do
        expect(bump).to system_call

        bump.retrieve_and_display_info_and_open_pr(c_basic, "basic-cask", [], ambiguous_cask: false)
      end
    end

    context "with a formula in a third-party tap" do
      let!(:tapped_formula) do
        formula("basic_formula", tap: Tap.fetch("user", "repo"), url: "https://brew.sh/test-1.2.3.tgz")
      end

      before do
        version_info = Homebrew::DevCmd::Bump::VersionBumpInfo.new(
          type:                    :formula,
          deprecated:              { general: false },
          multiple_versions:       { current: false, new: false },
          version_name:            "formula version:",
          current_version:         Homebrew::BumpVersionParser.new(general: Version.new("1.2.3")),
          new_version:             Homebrew::BumpVersionParser.new(general: Version.new("1.2.4")),
          repology_latest:         "not found",
          newer_than_upstream:     { general: false },
          duplicate_pull_requests: nil,
          open_bump_pull_requests: nil,
        )
        allow(bump).to receive(:retrieve_versions_by_arch).and_return(version_info)
      end

      it "passes the full name to bump-formula-pr" do
        expect(bump).to receive(:system)
          .with(HOMEBREW_BREW_FILE, "bump-formula-pr", "user/repo/basic_formula", "--version=1.2.4",
                "--no-browse", "--message=Created by `brew bump`")
          .and_return(true)

        bump.retrieve_and_display_info_and_open_pr(tapped_formula, "basic_formula", [], ambiguous_cask: false)
      end
    end

    context "with a formula whose version is synced with another formula" do
      let(:synced) { formula("synced", tap: CoreTap.instance, url: "https://brew.sh/synced-1.2.3.tgz") }
      let(:command) { described_class.new(["--no-pull-requests", "test"]) }

      before do
        stub_formula_loader(synced, "synced")
        stub_formula_loader(formula("peer", tap: CoreTap.instance, url: "https://brew.sh/peer-1.2.3.tgz"), "peer")
        allow(CoreTap.instance).to receive(:synced_versions_formulae).and_return([%w[synced peer]])
        version_info = Homebrew::DevCmd::Bump::VersionBumpInfo.new(
          type:                    :formula,
          version_name:            "formula version:",
          current_version:         Homebrew::BumpVersionParser.new(general: Version.new("1.2.3")),
          new_version:             Homebrew::BumpVersionParser.new(general: Version.new("1.2.4")),
          repology_latest:         "not found",
          duplicate_pull_requests: nil,
          open_bump_pull_requests: nil,
        )
        allow(command).to receive(:retrieve_versions_by_arch).and_return(version_info)
      end

      it "only names the other formulae to keep in sync" do
        expect { command.retrieve_and_display_info_and_open_pr(synced, "synced", []) }
          .to output(/^Version syncing: +synced version should be kept in sync with\n +peer\.$/).to_stdout
      end
    end

    it "notes when a newer upstream version was skipped due to release cooldown" do
      version_info = Homebrew::DevCmd::Bump::VersionBumpInfo.new(
        type:                      :formula,
        deprecated:                { general: false },
        multiple_versions:         { current: false, new: false },
        version_name:              "formula version:",
        current_version:           Homebrew::BumpVersionParser.new(general: Version.new("1.2.3")),
        new_version:               Homebrew::BumpVersionParser.new(general: Version.new("1.2.3")),
        repology_latest:           "not found",
        newer_than_upstream:       { general: false },
        cooldown_skipped_versions: { general: Version.new("1.2.4") },
        duplicate_pull_requests:   nil,
        open_bump_pull_requests:   nil,
      )
      allow(bump).to receive(:retrieve_versions_by_arch).and_return(version_info)

      expect { bump.retrieve_and_display_info_and_open_pr(f_basic, "basic_formula", [], ambiguous_cask: false) }
        .to output(<<~EOS).to_stdout
          ==> basic_formula has a new version in release cooldown
          Current formula version:  1.2.3
          Latest livecheck version: 1.2.4 (released less than 1 day ago)
          Bump-ready version:       1.2.3
        EOS
    end
  end

  describe "::retrieve_versions_by_arch" do
    before do
      allow(bump).to receive(:retrieve_pull_requests)
    end

    let(:newest_macos) { MacOSVersion.new(HOMEBREW_MACOS_NEWEST_SUPPORTED).to_sym }
    let(:c_macos_versions) do
      path = mktmpdir/"macos_versions_cask.rb"
      path.write <<~RUBY
        cask "macos_versions_cask" do
          on_monterey :or_newer do
            version "1.2.3"
            sha256 :no_check
          end

          url "https://brew.sh/foo-\#{version.dots_to_underscores}.zip"
          name "Foo"
          depends_on :macos

          app "Foo.app"
        end
      RUBY
      Homebrew::SimulateSystem.with(os: newest_macos, arch: :arm) { Cask::CaskLoader.from_path(path) }
    end

    def c_per_os
      path = mktmpdir/"per_os_cask.rb"
      path.write <<~RUBY
        cask "per_os_cask" do
          arch arm: "arm64", intel: "x64"
          os macos: "macos", linux: "linux"

          on_macos do
            version "1.0"
            sha256 :no_check

            app "Foo.app"
          end
          on_linux do
            version "1.5"
            sha256 :no_check

            depends_on arch: :x86_64

            binary "foo"
          end

          url "https://brew.sh/foo-\#{os}-\#{arch}-\#{version}.zip"
          name "Foo"
        end
      RUBY
      Homebrew::SimulateSystem.with(os: newest_macos, arch: :arm) { Cask::CaskLoader.from_path(path) }
    end

    it "reports that no versions are available when livecheck fails with a message that is not a version" do
      allow(Homebrew::Livecheck).to receive(:bump_versions)
        .and_raise("curl: (22) The requested URL returned error: 404")

      version_info = bump.retrieve_versions_by_arch(formula_or_cask: f_basic, repositories: [])

      expect(version_info.new_version).to eq(Homebrew::BumpVersionParser.new(general: "unable to get versions"))
    end

    it "bumps the available version when the other architecture has no version" do
      version_args = [:arm, :intel].map do |arch|
        cask = Homebrew::SimulateSystem.with(arch:) do
          Cask::CaskLoader.from_content(<<~RUBY)
            cask "single_arch_cask" do
              on_#{arch} do
                version "1.2.3"
              end
            end
          RUBY
        end
        allow(bump).to receive(:livecheck_result).and_return([Version.new("1.2.4"), nil])

        version_info = bump.retrieve_versions_by_arch(formula_or_cask: cask, repositories: [])
        bump.version_args_for_bump(
          current_version:   version_info.current_version,
          new_version:       version_info.new_version,
          multiple_versions: version_info.multiple_versions,
          name:              "single_arch_cask",
        )
      end
      expect(version_args).to eq([["--version=1.2.4"], ["--version=1.2.4"]])
    end

    it "resolves existing per-OS versions for each supported platform" do
      allow(bump).to receive(:livecheck_result) do
        if Homebrew::SimulateSystem.simulating_or_running_on_linux?
          [Version.new("1.6"), nil]
        else
          [Version.new("2.0"), nil]
        end
      end

      version_info = bump.retrieve_versions_by_arch(
        formula_or_cask: c_per_os, repositories: [],
      )
      expect(version_info.new_version).to eq(Homebrew::BumpVersionParser.new(
                                               arm:         Version.new("2.0"),
                                               intel:       Version.new("2.0"),
                                               linux_intel: Version.new("1.6"),
                                             ))
    end

    it "reuses the loaded cask source when checking platform versions" do
      cask = c_per_os
      allow(bump).to receive(:livecheck_result).and_return([Version.new("2.0"), nil])
      expect(Cask::CaskLoader).not_to receive(:from_path)

      bump.retrieve_versions_by_arch(formula_or_cask: cask, repositories: [])
    end

    context "when Linux livecheck returns no version" do
      before do
        allow(bump).to receive(:livecheck_result) do
          if Homebrew::SimulateSystem.simulating_or_running_on_linux?
            [nil, nil]
          else
            [Version.new("2.0"), nil]
          end
        end
      end

      it "does not emit a Linux bump" do
        version_info = bump.retrieve_versions_by_arch(formula_or_cask: c_per_os, repositories: [])
        expect(
          bump.version_args_for_bump(
            current_version:   version_info.current_version,
            new_version:       version_info.new_version,
            multiple_versions: version_info.multiple_versions,
            name:              "per-os-cask",
          ),
        ).to eq(["--version-arm=2.0", "--version-intel=2.0"])
      end
    end

    context "with an incomplete cooldown result" do
      before do
        allow(bump).to receive(:livecheck_result) do
          if Homebrew::SimulateSystem.simulating_or_running_on_linux?
            [Version.new("1.6"), nil]
          else
            [Version.new("2.0"), Version.new("2.1")]
          end
        end
      end

      it "keeps the result platform-specific" do
        version_info = bump.retrieve_versions_by_arch(formula_or_cask: c_per_os, repositories: [])
        expect(version_info.cooldown_skipped_versions).to eq({ arm: Version.new("2.1"), intel: Version.new("2.1") })
      end
    end

    it "resolves versions by architecture when a cask cannot be evaluated on Linux" do
      allow(bump).to receive(:livecheck_result).and_return([Version.new("1.2.4"), nil])

      version_info = Homebrew::SimulateSystem.with(os: newest_macos, arch: :arm) do
        bump.retrieve_versions_by_arch(
          formula_or_cask: c_macos_versions, repositories: [],
        )
      end
      expect(version_info.new_version).to eq(Homebrew::BumpVersionParser.new(general: Version.new("1.2.4")))
    end

    it "simulates only arm and consolidates to a general version when `depends_on arch:` restricts to arm-only",
       :aggregate_failures do
      c_arm_only = Cask::CaskLoader.from_content(+<<-RUBY)
        cask "arm_only_cask" do
          arch arm: "arm64", intel: "x64"

          version "1.2.3"
          sha256 :no_check

          url "https://brew.sh/test-\#{arch}.dmg"
          name "Arm Only Cask"
          desc "Arm only cask"
          homepage "https://brew.sh"

          depends_on arch: :arm64
        end
      RUBY

      allow(c_arm_only).to receive(:sourcefile_path).and_return(Pathname("arm_only_cask.rb"))
      allow(Cask::CaskLoader).to receive(:from_path).and_return(c_arm_only)
      expect(bump).to receive(:livecheck_result).once.and_return([Version.new("1.2.4"), nil])

      version_info = bump.retrieve_versions_by_arch(
        formula_or_cask: c_arm_only, repositories: [],
      )
      expect(version_info.new_version).to eq(Homebrew::BumpVersionParser.new(general: Version.new("1.2.4")))
    end

    it "simulates only intel and consolidates to a general version when `depends_on arch:` restricts to intel-only",
       :aggregate_failures do
      c_intel_only = Cask::CaskLoader.from_content(+<<-RUBY)
        cask "intel_only_cask" do
          arch arm: "arm64", intel: "x64"

          version "1.2.3"
          sha256 :no_check

          url "https://brew.sh/test-\#{arch}.dmg"
          name "Intel Only Cask"
          desc "Intel only cask"
          homepage "https://brew.sh"

          depends_on arch: :x86_64
        end
      RUBY

      allow(c_intel_only).to receive(:sourcefile_path).and_return(Pathname("intel_only_cask.rb"))
      allow(Cask::CaskLoader).to receive(:from_path).and_return(c_intel_only)
      expect(bump).to receive(:livecheck_result).once.and_return([Version.new("1.2.4"), nil])

      version_info = bump.retrieve_versions_by_arch(
        formula_or_cask: c_intel_only, repositories: [],
      )
      expect(version_info.new_version).to eq(Homebrew::BumpVersionParser.new(general: Version.new("1.2.4")))
    end

    it "records the upstream version skipped due to release cooldown", :aggregate_failures do
      expect(bump).to receive(:livecheck_result).once.and_return([Version.new("1.2.3"), Version.new("1.2.4")])

      version_info = bump.retrieve_versions_by_arch(
        formula_or_cask: f_basic, repositories: [],
      )
      expect(version_info.cooldown_skipped_versions).to eq({ general: Version.new("1.2.4") })
    end

    context "when a prerelease is chosen" do
      let!(:f_prerelease) do
        formula("prerelease_formula") do
          T.bind(self, T.class_of(Formula))
          desc "Prerelease formula"
          url "https://brew.sh/test-1.2.3-next.1.tgz"
          version "1.2.3-next.1"
        end
      end

      before do
        allow(Homebrew::Livecheck::SkipConditions).to receive(:skip_information).and_return(nil)
        allow(Homebrew::Livecheck).to receive(:latest_version).and_return(npm_version_info("1.2.4"))
        allow(DateTime).to receive(:now).and_return(DateTime.parse("2026-04-04T12:00:00Z"))
        stub_npm_registry(
          "1.2.3-next.1" => "2026-02-01T00:00:00.000Z",
          "1.2.4-next.2" => "2026-03-01T00:00:00.000Z",
          "1.2.4"        => "2026-04-04T00:00:00.000Z",
        )
      end

      it "records the npm release skipped due to cooldown" do
        version_info = bump.retrieve_versions_by_arch(formula_or_cask: f_prerelease, repositories: [])
        expect(version_info.cooldown_skipped_versions).to eq({ general: Version.new("1.2.4") })
      end
    end

    context "with multiple architectures" do
      let(:c_multi_arch) do
        Cask::CaskLoader.from_content(+<<-RUBY)
        cask "multi_arch_cask" do
          arch arm: "arm64", intel: "x64"

          version "1.2.3"
          sha256 :no_check

          url "https://brew.sh/test-\#{arch}.dmg"
          name "Multi Arch Cask"
          desc "Multi arch cask"
          homepage "https://brew.sh"
        end
        RUBY
      end

      before do
        allow(c_multi_arch).to receive(:sourcefile_path).and_return(Pathname("multi_arch_cask.rb"))
        allow(Cask::CaskLoader).to receive(:from_path).and_return(c_multi_arch)
      end

      it "records cooldown-skipped versions per architecture", :aggregate_failures do
        expect(bump).to receive(:livecheck_result).twice
                                                  .and_return([Version.new("1.2.3"), Version.new("1.2.4")],
                                                              [Version.new("1.2.3"), Version.new("1.2.5")])

        version_info = bump.retrieve_versions_by_arch(formula_or_cask: c_multi_arch, repositories: [])
        expect(version_info.cooldown_skipped_versions).to eq({ arm:   Version.new("1.2.5"),
                                                               intel: Version.new("1.2.4") })
      end
    end

    it "collects resource versions when the new version is higher" do
      allow(bump).to receive(:livecheck_result).and_return([Version.new("1.2.4"), nil])
      expect(bump).to receive(:collect_resource_versions).with(f_basic, "1.2.4").and_return([])

      bump.retrieve_versions_by_arch(formula_or_cask: f_basic, repositories: [])
    end

    context "with a formula containing a resource" do
      let(:f) do
        formula("resource_formula") do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/test-1.2.3.tgz"

          resource "foo" do
            url "https://brew.sh/foo-1.0.tar.gz"

            livecheck do
              url "https://brew.sh/foo/"
            end
          end
        end
      end

      it "records resource livecheck errors" do
        allow(bump).to receive(:livecheck_result).and_return([Version.new("1.2.4"), nil])
        allow(Homebrew::Livecheck).to receive(:resource_version).and_return(
          { status: "error", messages: ["First error\nMore detail\n\n", "Second error"] },
        )

        version_info = bump.retrieve_versions_by_arch(formula_or_cask: f, repositories: [])
        expect(version_info.resource_versions.first&.error).to eq("First error\nMore detail\nSecond error")
      end
    end

    it "does not collect resource versions when the new version is equal" do
      allow(bump).to receive(:livecheck_result).and_return([Version.new("1.2.3"), nil])
      expect(bump).not_to receive(:collect_resource_versions)

      bump.retrieve_versions_by_arch(formula_or_cask: f_basic, repositories: [])
    end

    it "does not collect resource versions when the new version is lower" do
      allow(bump).to receive(:livecheck_result).and_return([Version.new("1.2.2"), nil])
      expect(bump).not_to receive(:collect_resource_versions)

      bump.retrieve_versions_by_arch(formula_or_cask: f_basic, repositories: [])
    end
  end

  describe "::message?" do
    it "returns false when value is not a `Cask::DSL::Version` or string" do
      expect([bump.message?(Version.new("1.2.3")), bump.message?(nil)]).to all(be(false))
    end

    it "returns false when `Cask::DSL::Version` or string is not a message" do
      expect([bump.message?(Cask::DSL::Version.new("1.2.3,4")), bump.message?("Not a message string")])
        .to all(be(false))
    end

    it "returns true when `Cask::DSL::Version` or string is a message" do
      message_strings = [
        "error: message",
        "skipped",
        "skipped - deprecated",
        "unable to get versions",
        "unable to get throttled versions",
      ]
      message_strings.each do |message_string|
        expect([bump.message?(Cask::DSL::Version.new(message_string)), bump.message?(message_string)])
          .to all(be(true))
      end
    end
  end

  describe "::version_args_for_bump" do
    def current_general = Homebrew::BumpVersionParser.new(general: "1.2.5")
    let(:new_split) do
      Homebrew::BumpVersionParser.new(
        arm:   "1.2.6",
        intel: "1.2.5",
      )
    end

    def current_split
      Homebrew::BumpVersionParser.new(
        arm:   "1.2.3",
        intel: "1.2.2",
      )
    end

    def new_general = Homebrew::BumpVersionParser.new(general: "1.2.4")

    it "emits only changed arch arguments when a general cask version becomes arch-specific" do
      expect(
        bump.version_args_for_bump(current_version:   current_general,
                                   new_version:       new_split,
                                   multiple_versions: { current: false, new: true },
                                   name:              "foo"),
      ).to eq(["--version-arm=1.2.6"])
    end

    it "emits arch arguments for both architectures when split cask versions merge" do
      expect(
        bump.version_args_for_bump(current_version:   current_split,
                                   new_version:       new_general,
                                   multiple_versions: { current: true, new: false },
                                   name:              "foo"),
      ).to eq(["--version-arm=1.2.4", "--version-intel=1.2.4"])
    end

    it "keeps existing split-to-split routing" do
      new_split = Homebrew::BumpVersionParser.new(
        arm:   "1.2.4",
        intel: "1.2.2",
      )

      expect(
        bump.version_args_for_bump(current_version:   current_split,
                                   new_version:       new_split,
                                   multiple_versions: { current: true, new: true },
                                   name:              "foo"),
      ).to eq(["--version-arm=1.2.4"])
    end

    it "keeps existing general version routing" do
      expect(
        bump.version_args_for_bump(current_version:   current_general,
                                   new_version:       new_general,
                                   multiple_versions: { current: false, new: false },
                                   name:              "foo"),
      ).to eq(["--version=1.2.4"])
    end

    it "ignores message versions in arch-specific routing" do
      new_split = Homebrew::BumpVersionParser.new(
        arm:   "1.2.6",
        intel: "skipped",
      )

      expect(
        bump.version_args_for_bump(current_version:   current_general,
                                   new_version:       new_split,
                                   multiple_versions: { current: false, new: true },
                                   name:              "foo"),
      ).to eq(["--version-arm=1.2.6"])
    end

    it "emits Linux platform arguments with hyphenated names" do
      current_version = Homebrew::BumpVersionParser.new(
        arm:         "1.0",
        intel:       "1.0",
        linux_intel: "1.5",
      )
      new_version = Homebrew::BumpVersionParser.new(
        arm:         "2.0",
        intel:       "2.0",
        linux_intel: "1.6",
      )

      expect(
        bump.version_args_for_bump(current_version:, new_version:,
                                   multiple_versions: { current: true, new: true }, name: "foo"),
      ).to eq(["--version-arm=2.0", "--version-intel=2.0", "--version-linux-intel=1.6"])
    end
  end

  describe "::retrieve_versions_by_arch with release cooldowns" do
    subject(:bump) { described_class.new(["--no-pull-requests", "test"]) }

    before do
      allow(DateTime).to receive(:now).and_return(DateTime.parse("2026-04-04T12:00:00Z"))
      allow(f_basic).to receive(:livecheck).and_return(f_basic.livecheck.dup)
    end

    # The new version and the newest version skipped due to the release cooldown, if any.
    def versions_with_cooldown(current)
      allow(f_basic.stable).to receive(:version).and_return(Version.new(current))
      info = bump.retrieve_versions_by_arch(formula_or_cask: f_basic, repositories: [])
      [info.new_version.general, info.cooldown_skipped_versions[:general]]
    end

    def version_with_cooldown(version_info, current)
      allow(Homebrew::Livecheck).to receive(:latest_version).and_return(version_info)
      versions_with_cooldown(current).first
    end

    def stub_gem_versions(content)
      allow(Utils::Curl).to receive(:curl_supports_fail_with_body?).and_return(true)
      allow(Utils::Curl).to receive(:curl_output)
        .with(
          "--no-fail",
          "--fail-with-body",
          "--compressed",
          "--location",
          "--max-redirs",
          "5",
          "--silent",
          "https://rubygems.org/api/v1/versions/example-package.json",
          connect_timeout: 15,
          max_time:        55,
          retries:         0,
          timeout:         60,
        )
        .and_return([content, "", instance_double(Process::Status, success?: true)])
    end

    it "uses RubyGems version creation times" do
      version_info = {
        latest: "1.2.4",
        meta:   {
          strategy: "RubyGems",
          url:      {
            original: "https://rubygems.org/downloads/example-package-1.2.3.gem",
            strategy: "https://rubygems.org/api/v1/versions/example-package/latest.json",
          },
        },
      }
      content = <<~JSON
        [
          {
            "created_at": "2026-04-04T00:00:00.000Z",
            "number": "1.2.4",
            "platform": "ruby",
            "prerelease": false
          },
          {
            "created_at": "2026-04-02T00:00:00.000Z",
            "number": "1.2.3",
            "platform": "ruby",
            "prerelease": false
          }
        ]
      JSON

      stub_gem_versions(content)

      expect(version_with_cooldown(version_info, "1.2.2")).to eq(Version.new("1.2.3"))
    end

    it "uses platform-specific RubyGems releases for native gems" do
      version_info = {
        latest: "1.2.4",
        meta:   {
          strategy: "RubyGems",
          url:      {
            original: "https://rubygems.org/downloads/example-package-1.2.3-arm64-darwin.gem",
            strategy: "https://rubygems.org/api/v1/versions/example-package/latest.json",
          },
        },
      }
      content = <<~JSON
        [
          {
            "created_at": "2026-04-04T00:00:00.000Z",
            "number": "1.2.4",
            "platform": "arm64-darwin",
            "prerelease": false
          },
          {
            "created_at": "2026-04-02T00:00:00.000Z",
            "number": "1.2.3",
            "platform": "arm64-darwin",
            "prerelease": false
          },
          {
            "created_at": "2026-03-01T00:00:00.000Z",
            "number": "1.2.4",
            "platform": "ruby",
            "prerelease": false
          },
          {
            "created_at": "2026-02-01T00:00:00.000Z",
            "number": "1.2.3",
            "platform": "ruby",
            "prerelease": false
          }
        ]
      JSON

      stub_gem_versions(content)

      expect(version_with_cooldown(version_info, "1.2.2")).to eq(Version.new("1.2.3"))
    end

    it "uses crates.io index publish times" do
      f_basic.livecheck.url "https://static.crates.io/crates/example-crate/example-crate-1.2.2.crate"
      allow(Homebrew::Livecheck::Strategy).to receive(:page_content).and_return({
        content: <<~JSON,
          {"name":"example-crate","vers":"1.2.3","yanked":false,"pubtime":"2026-04-01T00:00:00Z"}
          {"name":"example-crate","vers":"1.2.4","yanked":true,"pubtime":"2026-04-02T00:00:00Z"}
          {"name":"example-crate","vers":"1.2.5","yanked":false,"pubtime":"2026-04-04T00:00:00Z"}
        JSON
      })

      expect(versions_with_cooldown("1.2.2").first).to eq(Version.new("1.2.3"))
    end

    it "keeps the current version when every newer release is in cooldown" do
      f_basic.livecheck.url "https://static.crates.io/crates/example-crate/example-crate-1.2.2.crate"
      allow(Homebrew::Livecheck::Strategy).to receive(:page_content).and_return({
        content: <<~JSON,
          {"name":"example-crate","vers":"1.2.5","yanked":false,"pubtime":"2026-04-04T00:00:00Z"}
        JSON
      })

      expect(versions_with_cooldown("1.2.2").first).to eq(Version.new("1.2.2"))
    end

    it "keeps the npm match when its cooldown expires and history only provides dates" do
      f_basic.livecheck.strategy(:npm) { |json| json["version"] if json["name"] == "example-package" }
      stub_npm_registry("1.2.4" => "2026-04-02T00:00:00Z")

      expect(version_with_cooldown(npm_version_info("1.2.4"), "1.2.3")).to eq(Version.new("1.2.4"))
    end

    it "returns an eligible latest npm match before running the block on older manifests" do
      f_basic.livecheck.url "https://registry.npmjs.org/example-package/-/example-package-1.2.3.tgz"
      f_basic.livecheck.strategy(:npm) { |json| json["version"] if json["engines"]["node"] == ">=18" }
      allow(Homebrew::Livecheck::Strategy).to receive(:page_content).and_return({
        content: '{"version":"1.2.5","engines":{"node":">=18"}}',
      })
      stub_npm_registry("1.2.4" => "2026-04-01T00:00:00Z", "1.2.5" => "2026-04-02T00:00:00Z")

      expect(versions_with_cooldown("1.2.3")).to eq([Version.new("1.2.5"), nil])
    end

    it "checks the npm publication date of the manifest that supplied the latest version" do
      f_basic.livecheck.url "https://registry.npmjs.org/example-package/-/example-package-1.2.3.tgz"
      f_basic.livecheck.strategy(:npm) { |json| json["appVersion"] }
      allow(Homebrew::Livecheck::Strategy).to receive(:page_content).and_return({
        content: '{"version":"1.2.5","appVersion":"1.2.4"}',
      })
      stub_npm_registry("1.2.4" => "2026-04-01T00:00:00Z", "1.2.5" => "2026-04-04T00:00:00Z")

      expect(versions_with_cooldown("1.2.3")).to eq([Version.new("1.2.3"), Version.new("1.2.4")])
    end

    context "with a PyPI strategy block" do
      before do
        allow(f_basic).to receive(:livecheck_defined?).and_return(true)
        f_basic.livecheck.url "https://files.pythonhosted.org/packages/ab/cd/ef/example-1.2.3.tar.gz"
      end

      def stub_pypi_releases(info_version, dates)
        releases = dates.to_h do |version, date|
          [version, [{ "url" => "example-#{version}.tar.gz", "upload_time_iso_8601" => date }]]
        end
        content = { info: { version: info_version }, releases:, urls: releases.fetch(info_version) }.to_json
        allow(Homebrew::Livecheck::Strategy).to receive(:page_content).and_return({ content: })
      end

      it "checks the selected prerelease even when the stable release is old enough" do
        stub_pypi_releases("1.2.9", "1.2.9" => "2026-04-01", "1.3.0rc1" => "2026-04-02", "1.3.0rc2" => "2026-04-04")
        f_basic.livecheck.strategy(:pypi) { |json| json["releases"].keys.grep(/rc/).max }
        expect(versions_with_cooldown("1.3.0rc1"))
          .to eq([Version.new("1.3.0rc1"), Version.new("1.3.0rc2")])
      end

      it "limits each historical lookup to that release" do
        stub_pypi_releases("1.2.5", "1.2.3" => "2026-04-01", "1.2.4" => "2026-04-02", "1.2.5" => "2026-04-04")
        f_basic.livecheck.strategy(:pypi) { |json| json["releases"].keys.max }
        expect(versions_with_cooldown("1.2.3"))
          .to eq([Version.new("1.2.4"), Version.new("1.2.5")])
      end

      it "uses the eligible info version before evaluating older releases" do
        stub_pypi_releases("1.2.5", "1.2.4" => "2026-04-01", "1.2.5" => "2026-04-02", "1.2.6rc1" => "2026-04-04")
        f_basic.livecheck.strategy(:pypi) do |json|
          json["info"]["version"] if json["releases"].fetch("1.2.5")
        end
        expect(versions_with_cooldown("1.2.3")).to eq([Version.new("1.2.5"), nil])
      end

      it "checks an eligible selected prerelease before older PyPI entries" do
        stub_pypi_releases("1.2.9", "1.2.9" => "2026-04-01", "1.3.0rc2" => "2026-04-02")
        f_basic.livecheck.strategy(:pypi) { |json| json["releases"].keys.grep(/rc/).fetch(0) }
        expect(versions_with_cooldown("1.3.0rc1")).to eq([Version.new("1.3.0rc2"), nil])
      end

      it "checks an extracted info version before older PyPI entries" do
        stub_pypi_releases("1.2.5.post1", "1.2.4" => "2026-04-01", "1.2.5.post1" => "2026-04-02")
        f_basic.livecheck.strategy(:pypi) do |json|
          json["info"]["version"].delete_suffix(".post1") if json["releases"].fetch("1.2.5.post1")
        end
        expect(versions_with_cooldown("1.2.3")).to eq([Version.new("1.2.5"), nil])
      end
    end

    it "uses semver precedence for npm prerelease versions" do
      stub_npm_registry(
        "1.2.3-next.1" => "2026-02-01T00:00:00.000Z",
        "1.2.4-next.2" => "2026-03-01T00:00:00.000Z",
        "1.2.4"        => "2026-04-04T00:00:00.000Z",
      )

      expect(version_with_cooldown(npm_version_info("1.2.4"), "1.2.3-next.1"))
        .to eq(Version.new("1.2.4-next.2"))
    end

    it "checks the npm cooldown when the current version is a prerelease of the latest" do
      stub_npm_registry(
        "1.2.3-next.1" => "2026-02-01T00:00:00.000Z",
        "1.2.3"        => "2026-04-02T00:00:00.000Z",
      )

      expect(version_with_cooldown(npm_version_info("1.2.3"), "1.2.3-next.1"))
        .to eq(Version.new("1.2.3"))
    end
  end

  describe "::retrieve_pull_requests" do
    def name = "basic_formula"
    def version = "1.2.3"
    let(:title) { "#{name} #{version}" }
    let(:pull_requests) { [] }

    def pull_url = "https://github.com/Homebrew/homebrew-tap/pull"

    before do
      allow(f_basic).to receive(:tap).and_return(Tap.fetch("homebrew/tap"))
      allow(GitHub).to receive(:fetch_pull_requests).and_return(pull_requests)
      add_pull_request(title, 100)
    end

    def add_pull_request(title, number)
      pull_requests.append({
        "number"   => number,
        "title"    => title,
        "state"    => "open",
        "html_url" => "#{pull_url}/#{number}",
      })
    end

    it "outputs all pull requests API returned when given a version" do
      title_2 = "#{name}: update to #{version}"
      add_pull_request(title_2, 101)
      expect(bump.retrieve_pull_requests(f_basic, version:)).to eq(
        "#{title} (#{pull_url}/100), #{title_2} (#{pull_url}/101)",
      )
    end

    it "filters pull requests when not given a version" do
      add_pull_request("#{name}: fix an issue with formula", 101)
      add_pull_request("some other PR with #{name} #{version}", 102)
      expect(bump.retrieve_pull_requests(f_basic)).to eq("#{title} (#{pull_url}/100)")
    end

    it "searches using the short name for packages in non-core taps", :aggregate_failures do
      allow(c_basic).to receive(:tap).and_return(Tap.fetch("homebrew/tap"))
      expect(c_basic.full_name).to eq("homebrew/tap/basic_cask")
      expect(GitHub).to receive(:fetch_pull_requests).with("basic_cask", anything, state: "open", version: nil)
                                                     .and_return([])
      bump.retrieve_pull_requests(c_basic, state: "open")
    end
  end

  it "checks a formula once without a platform-specific version" do
    expect(bump.version_systems(f_basic)).to eq([[nil, :arm, :general]])
  end

  it "shows the current and livecheck versions together" do
    allow(bump).to receive(:livecheck_result).and_return([Version.new("1.2.3"), nil])
    info = bump.retrieve_versions_by_arch(formula_or_cask: f_basic, repositories: [])
    expect { bump.display_versions(f_basic, "basic", info) }
      .to output(/Current formula version:  1\.2\.3\nLatest livecheck version: 1\.2\.3/).to_stdout
  end

  def stub_livecheck_version(version)
    allow(Homebrew::Livecheck).to receive(:bump_versions).and_return([Version.new(version), nil])
  end

  describe "#run" do
    # Matches output that checks exactly these packages, in order.
    def checks_of(*names)
      checks = names.map { |name| "==> #{Regexp.escape(name)}\n[^=]*" }.join
      /\A#{checks}\z/
    end

    def write_formula(name)
      write_test_file(CoreTap.instance.new_formula_path(name), <<~RUBY)
        class #{Formulary.class_s(name)} < Formula
          url "https://brew.sh/#{name}-1.0.tar.gz"
        end
      RUBY
      CoreTap.instance.clear_cache
    end

    def write_cask(token)
      write_test_file(CoreCaskTap.instance.new_cask_path(token), <<~RUBY)
        cask "#{token}" do
          version "1.0"
          sha256 :no_check

          url "https://brew.sh/#{token}-\#{version}.zip"
        end
      RUBY
      CoreCaskTap.instance.clear_cache
    end

    before do
      allow(Utils::GemSetup).to receive(:install_bundler_gems!)
      allow(CoreTap.instance).to receive(:autobump).and_return([])
      allow(CoreCaskTap.instance).to receive(:autobump).and_return([])
      stub_livecheck_version("2.0")
    end

    it "requires a package type with `--auto`" do
      expect { described_class.new(["--auto", "--tap=user/repo"]).run }
        .to raise_error(UsageError, /`--formula` or `--cask` must be passed with `--auto`/)
    end

    it "requires a tap with `--auto`" do
      expect { described_class.new(["--auto", "--formula"]).run }
        .to raise_error(UsageError, /`--tap=` must be passed with `--auto`/)
    end

    it "requires the tap to autobump packages of the given type with `--auto`" do
      expect { described_class.new(["--auto", "--cask", "--tap=user/repo"]).run }
        .to raise_error(UsageError, /No autobumped casks found/)
    end

    it "checks a tap's autobumped formulae, but only the first of each synced group with `--bump-synced`" do
      ENV["HOMEBREW_TEST_BOT_AUTOBUMP"] = "1"
      %w[testball synced-first synced-second unlisted].each { |name| write_formula(name) }
      allow(CoreTap.instance).to receive_messages(autobump:                 %w[testball synced-first synced-second],
                                                  synced_versions_formulae: [%w[synced-first synced-second]])
      command = described_class.new(["--auto", "--formula", "--bump-synced", "--no-pull-requests",
                                     "--tap=homebrew/core"])

      expect { command.run }.to output(checks_of("synced-first", "testball")).to_stdout
    end

    it "checks a tap's autobumped casks with `--auto --cask`" do
      ENV["HOMEBREW_TEST_BOT_AUTOBUMP"] = "1"
      %w[autobumped unlisted].each { |token| write_cask(token) }
      allow(CoreCaskTap.instance).to receive(:autobump).and_return(["autobumped"])
      command = described_class.new(["--auto", "--cask", "--no-pull-requests", "--tap=homebrew/cask"])

      expect { command.run }.to output(checks_of("autobumped")).to_stdout
    end

    it "checks every formula and cask of a third-party tap with `--tap`" do
      directory = mktmpdir
      formula_file = write_test_file(directory/"tapped-formula.rb", <<~RUBY)
        class TappedFormula < Formula
          url "https://brew.sh/tapped-formula-1.0.tar.gz"
        end
      RUBY
      cask_file = write_test_file(directory/"tapped-cask.rb", <<~RUBY)
        cask "tapped-cask" do
          version "1.0"
          sha256 :no_check

          url "https://brew.sh/tapped-cask-\#{version}.zip"
        end
      RUBY
      allow(Tap.fetch("user/repo")).to receive_messages(formula_files: [formula_file], cask_files: [cask_file])

      expect { described_class.new(["--no-pull-requests", "--tap=user/repo"]).run }
        .to output(checks_of("tapped-cask", "tapped-formula")).to_stdout
    end

    it "checks every known formula and cask without named arguments" do
      write_formula("testball")
      write_cask("test-cask")

      expect { described_class.new(["--no-pull-requests"]).run }
        .to output(checks_of("test-cask", "testball")).to_stdout
    end

    it "does not check autobumped formulae with `--no-autobump`" do
      %w[autobumped manual].each { |name| write_formula(name) }
      allow(CoreTap.instance).to receive(:autobump).and_return(["autobumped"])

      expect { described_class.new(["--no-autobump", "--formula", "--no-pull-requests"]).run }
        .to output(checks_of("manual")).to_stdout
    end

    it "does not check autobumped casks with `--no-autobump`" do
      %w[autobumped manual].each { |token| write_cask(token) }
      allow(CoreCaskTap.instance).to receive(:autobump).and_return(["autobumped"])

      expect { described_class.new(["--no-autobump", "--cask", "--no-pull-requests"]).run }
        .to output(checks_of("manual")).to_stdout
    end

    it "only checks packages whose names start with the `--start-with` value" do
      %w[alpha beta bravo].each { |name| write_formula(name) }

      expect { described_class.new(["--start-with=b", "--formula", "--no-pull-requests"]).run }
        .to output(checks_of("beta", "bravo")).to_stdout
    end

    context "with `--repology`" do
      before do
        write_cask("test-cask")
        stub_const("HOMEBREW_BREWED_CURL_PATH", mktmpdir/"curl")
        allow(Utils::Curl).to receive(:curl_supports_tls13?).and_return(true)
        allow(Repology).to receive(:single_package_query)
      end

      it "shows the newest version of a cask in Repology's cask repository" do
        allow(Repology).to receive(:single_package_query).with("test-cask", repository: "homebrew_casks")
                                                         .and_return({ "test-cask" => [{ "status"  => "newest",
                                                                                         "version" => "3.0" }] })

        expect { described_class.new(["--repology", "--cask", "--no-pull-requests", "test-cask"]).run }
          .to output(/^Latest Repology version:  3\.0$/).to_stdout
      end

      it "installs a `curl` that supports Repology's TLS version when the system one does not", :aggregate_failures do
        allow(Utils::Curl).to receive(:curl_supports_tls13?).and_return(false)
        curl = formula("curl", url: "https://brew.sh/curl-1.0.tar.gz")
        stub_formula_loader(curl, call_original: true)
        expect(curl).to receive(:ensure_installed!).with(reason: "Repology queries")

        expect { described_class.new(["--repology", "--cask", "--no-pull-requests", "test-cask"]).run }
          .to output.to_stdout
      end

      it "warns when no `curl` that supports Repology's TLS version is available" do
        allow(Utils::Curl).to receive(:curl_supports_tls13?).and_return(false)
        allow(Formula).to receive(:[]).and_call_original
        allow(Formula).to receive(:[]).with("curl").and_raise(FormulaUnavailableError.new("curl"))

        expect { described_class.new(["--repology", "--cask", "--no-pull-requests", "test-cask"]).run }
          .to output(/A newer `curl` is required for Repology queries/).to_stderr
          .and output.to_stdout
      end
    end

    context "when GitHub API requests fail" do
      def github_error = GitHub::API::Error.new("server error")

      before do
        %w[first second third fourth fifth].each { |name| write_formula(name) }
        allow(GitHub::API).to receive(:credentials).and_return(nil)
      end

      it "waits for the rate limit to reset, then checks the package again", :aggregate_failures do
        error = GitHub::API::RateLimitExceededError.new("Rate limit exceeded", reset: 0, resource: "core", limit: 60)
        rate_limited = ->(*, **) { raise error }
        no_pull_requests = ->(*, **) { [] }
        allow(GitHub).to receive(:fetch_pull_requests).and_invoke(rate_limited, no_pull_requests)
        expect(GitHub::API).to receive(:sleep_for_rate_limit).with(error).once

        expect { described_class.new(["--formula", "first"]).run }
          .to output(/Open bump pull requests:  none/).to_stdout
      end

      it "stops when authentication fails" do
        allow(GitHub).to receive(:fetch_pull_requests)
          .and_raise(GitHub::API::AuthenticationFailedError.new(:none, "Bad credentials"))

        expect { described_class.new(["--formula", "first", "second"]).run }
          .to raise_error(GitHub::API::AuthenticationFailedError)
      end

      it "retries a package with increasing waits before skipping it" do
        allow(GitHub).to receive(:fetch_pull_requests).and_raise(github_error)

        expect { described_class.new(["--formula", "first"]).run }.to output(<<~EOS).to_stderr
          Error: first: retrying in 2s after a GitHub API error: server error
          Error: first: retrying in 4s after a GitHub API error: server error
          Error: first: retrying in 8s after a GitHub API error: server error
          Error: first: skipped after a GitHub API error: server error
        EOS
      end

      it "aborts once five packages in a row have been skipped" do
        allow(GitHub).to receive(:fetch_pull_requests).and_raise(github_error)

        expect { described_class.new(["--formula", "first", "second", "third", "fourth", "fifth"]).run }
          .to output(/Error: Aborting after 5 consecutive GitHub API errors: server error/).to_stderr
          .and raise_error(SystemExit)
      end
    end
  end

  describe "#retrieve_versions_by_arch" do
    subject(:bump) { described_class.new(["--no-pull-requests", "test"]) }

    def new_version_of(formula)
      bump.retrieve_versions_by_arch(formula_or_cask: formula, repositories: []).new_version.general
    end

    it "reports the reason a `livecheck` block gives for skipping a formula" do
      skipped = formula("skipped") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/skipped-1.0.tar.gz"

        livecheck do
          skip "No longer developed"
        end
      end

      expect(new_version_of(skipped)).to eq("skipped - No longer developed")
    end

    it "reports the status that makes livecheck skip a formula without a reason" do
      deprecated = formula("deprecated") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/deprecated-1.0.tar.gz"

        deprecate! date: "2020-01-01", because: :unmaintained
      end

      expect(new_version_of(deprecated)).to eq("skipped - deprecated")
    end

    it "reports the error that stops livecheck checking the formula a `livecheck` block refers to" do
      write_test_file(CoreTap.instance.new_formula_path("head-only"), <<~RUBY)
        class HeadOnly < Formula
          head "https://github.com/Homebrew/brew.git", branch: "main"
        end
      RUBY
      referencing = formula("referencing") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/referencing-1.0.tar.gz"

        livecheck do
          formula "head-only"
        end
      end

      expect(new_version_of(referencing)).to eq("error: HEAD only formula must be installed to be checkable")
    end

    it "reports an error raised while checking for new versions" do
      allow(Homebrew::Livecheck).to receive(:bump_versions).and_raise("connection refused")

      expect(new_version_of(f_basic)).to eq("error: connection refused")
    end

    it "uses a newer Repology version when livecheck only finds a version older than the current one" do
      stub_livecheck_version("1.2.2")
      repositories = [{ "status" => "newest", "version" => "1.2.5" }]

      expect(bump.retrieve_versions_by_arch(formula_or_cask: f_basic, repositories:).new_version.general)
        .to eq(Version.new("1.2.5"))
    end
  end

  describe "#retrieve_pull_requests" do
    it "finds no pull requests when GitHub rejects the search" do
      allow(f_basic).to receive(:tap).and_return(Tap.fetch("homebrew/tap"))
      allow(GitHub).to receive(:fetch_pull_requests)
        .and_raise(GitHub::API::ValidationFailedError.new("Validation Failed", []))

      expect(bump.retrieve_pull_requests(f_basic, version: "1.2.4")).to be_nil
    end
  end

  describe "#display_versions" do
    subject(:bump) { described_class.new(["--repology", "--no-pull-requests", "test"]) }

    before { stub_livecheck_version("1.2.4") }

    def displayed_versions(formula)
      repositories = [{ "status" => "newest", "version" => "1.2.5" }]
      info = bump.retrieve_versions_by_arch(formula_or_cask: formula, repositories:)
      bump.display_versions(formula, formula.name, info)
    end

    it "shows the Repology version with `--repology`" do
      expect { displayed_versions(f_basic) }.to output(/^Latest Repology version:  1\.2\.5$/).to_stdout
    end

    it "does not show the Repology version of a versioned formula" do
      versioned = formula("basic_formula@1", url: "https://brew.sh/test-1.2.3.tgz")

      expect { displayed_versions(versioned) }.not_to output(/Repology/).to_stdout
    end

    it "does not show the Repology version when opening pull requests on CI for a formula with a `livecheck` block" do
      ENV["CI"] = "1"
      allow(f_basic).to receive(:livecheck_defined?).and_return(true)
      command = described_class.new(["--repology", "--open-pr", "test"])
      info = bump.retrieve_versions_by_arch(formula_or_cask: f_basic, repositories: [])

      expect { command.display_versions(f_basic, "basic_formula", info) }.not_to output(/Repology/).to_stdout
    end
  end

  describe "#version_systems" do
    it "checks macOS versions on the newest macOS when not running on macOS" do
      cask = Cask::CaskLoader.from_content(<<~RUBY)
        cask "per-os-cask" do
          on_macos do
            version "1.0"
          end
          on_linux do
            version "1.5"
          end
        end
      RUBY
      newest_macos = MacOSVersion.new(HOMEBREW_MACOS_NEWEST_SUPPORTED).to_sym

      expect(Homebrew::SimulateSystem.with(os: :linux) { bump.version_systems(cask) }).to eq([
        [newest_macos, :arm, :arm],
        [newest_macos, :intel, :intel],
        [:linux, :arm, :linux_arm],
        [:linux, :intel, :linux_intel],
      ])
    end
  end

  describe "#retrieve_and_display_info_and_open_pr" do
    subject(:bump) { described_class.new(["--open-pr", "test"]) }

    before do
      stub_livecheck_version("1.2.4")
      allow(GitHub).to receive_messages(fetch_pull_requests: [], too_many_open_prs?: false)
    end

    it "refuses to open a pull request when too many are open" do
      allow(GitHub).to receive(:too_many_open_prs?).and_return(true)

      expect { bump.retrieve_and_display_info_and_open_pr(f_basic, "basic_formula", []) }
        .to output(/You have too many PRs open: close or merge some first!/).to_stderr
        .and output.to_stdout
        .and raise_error(SystemExit)
    end

    it "explains why a formula with a `livecheck` block is not bumped to a newer Repology version" do
      allow(f_basic).to receive(:livecheck_defined?).and_return(true)
      allow(bump).to receive(:system).and_return(true)
      repositories = [{ "status" => "newest", "version" => "1.2.5" }]

      expect { bump.retrieve_and_display_info_and_open_pr(f_basic, "basic_formula", repositories) }
        .to output(/^basic_formula was not bumped to the Repology version because it has a `livecheck` block\.$/)
        .to_stdout
    end

    context "with a formula whose version is synced with another formula" do
      let(:synced) { formula("synced", url: "https://brew.sh/synced-1.2.3.tgz", tap: CoreTap.instance) }

      before do
        stub_formula_loader(synced, "synced")
        stub_formula_loader(formula("peer", url: "https://brew.sh/peer-1.2.3.tgz", tap: CoreTap.instance), "peer")
        allow(CoreTap.instance).to receive(:synced_versions_formulae).and_return([%w[synced peer]])
      end

      it "names the formulae to keep in sync" do
        command = described_class.new(["--no-pull-requests", "test"])

        expect { command.retrieve_and_display_info_and_open_pr(synced, "synced", []) }
          .to output(/^Version syncing: +synced version should be kept in sync with\n.*\bpeer\.$/).to_stdout
      end

      it "bumps the synced formulae in the same pull request with `--bump-synced`", :aggregate_failures do
        command = described_class.new(["--open-pr", "--bump-synced", "test"])
        expect(command).to receive(:system)
          .with(HOMEBREW_BREW_FILE, "bump-formula-pr", "synced", "--version=1.2.4", "--no-browse",
                "--message=Created by `brew bump`", a_string_matching(/\A--bump-synced=.*\bpeer\z/))
          .and_return(true)

        expect { command.retrieve_and_display_info_and_open_pr(synced, "synced", []) }.to output.to_stdout
      end
    end

    context "with a formula whose resources have `livecheck` blocks" do
      let(:f) do
        formula("resource_formula") do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/test-1.2.3.tgz"

          resource "parent-version" do
            url "https://brew.sh/parent-version-1.2.3.tar.gz"

            livecheck do
              formula :parent
            end
          end

          %w[outdated current newer unversioned].each do |name|
            resource name do
              url "https://brew.sh/#{name}-1.0.tar.gz"

              livecheck do
                url "https://brew.sh/#{name}/"
              end
            end
          end
        end
      end

      before do
        allow(Homebrew::Livecheck).to receive(:resource_version) do |resource|
          {
            "outdated"    => { version: { current: "1.0", latest: "1.1", outdated: true } },
            "current"     => { version: { current: "1.0", latest: "1.0", outdated: false } },
            "newer"       => { version: { current: "1.0", latest: "0.9", newer_than_upstream: true } },
            "unversioned" => { status: "skipped" },
          }.fetch(resource.name)
        end
      end

      it "shows how each resource version compares to the latest one" do
        command = described_class.new(["--no-pull-requests", "test"])

        expect { command.retrieve_and_display_info_and_open_pr(f, "resource_formula", []) }
          .to output(a_string_ending_with(<<~EOS)).to_stdout
            Resources with livecheck:
              parent-version: 1.2.3 -> 1.2.4
              outdated: 1.0 -> 1.1
              current: 1.0 -> 1.0
              newer: 1.0 -> 0.9 (newer than upstream)
          EOS
      end

      it "passes the checked resource versions to `brew bump-formula-pr`", :aggregate_failures do
        resource_versions = [
          { name: "parent-version", current_version: "1.2.3", latest_version: "1.2.4" },
          { name: "outdated", current_version: "1.0", latest_version: "1.1" },
          { name: "current", current_version: "1.0", latest_version: "1.0" },
          { name: "newer", current_version: "1.0", latest_version: "0.9" },
        ]
        expect(bump).to receive(:system)
          .with(HOMEBREW_BREW_FILE, "bump-formula-pr", "resource_formula", "--version=1.2.4", "--no-browse",
                "--message=Created by `brew bump`", "--resource-versions=#{resource_versions.to_json}")
          .and_return(true)

        expect { bump.retrieve_and_display_info_and_open_pr(f, "resource_formula", []) }.to output.to_stdout
      end
    end
  end
end
