# typed: true
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/bump-cask-pr"
require "bump_version_parser"

RSpec.describe Homebrew::DevCmd::BumpCaskPr do
  subject(:bump_cask_pr) { described_class.new(["test"]) }

  def newest_macos = MacOSVersion.new(HOMEBREW_MACOS_NEWEST_SUPPORTED).to_sym
  let(:c) do
    Cask::Cask.new("test") do
      version "0.0.1,2"

      url "https://brew.sh/test-0.0.1.dmg"
      name "Test"
      desc "Test cask"
      homepage "https://brew.sh"
    end
  end

  it_behaves_like "parseable arguments"

  it "parses combined platform version arguments" do
    command = described_class.new(["--version-arm=2.0", "--version-linux-intel=1.6", "test"])
    expect([command.args.version_arm, command.args.version_linux_intel]).to eq(["2.0", "1.6"])
  end

  context "without creating a pull request" do
    before do
      CoreCaskTap.instance.path.cd do
        system "git", "init"
        system "git", "remote", "add", "origin", "https://github.com/Homebrew/homebrew-cask"
      end
    end

    it "updates a Cask", :aggregate_failures, :cask, :integration_test do
      # Skip the autobump list check, which downloads the cask API.
      expect do
        brew "bump-cask-pr", "--write-only", "--no-audit", "--no-style", "--version=1.2.4",
             "--sha256=:no_check", "local-caffeine", "HOMEBREW_TEST_BOT_AUTOBUMP" => "1"
      end.to be_a_success
      expect(Cask::CaskLoader.load("local-caffeine").version.to_s).to eq("1.2.4")
    end
  end

  describe "#run" do
    context "without publishing" do
      let(:cask_path) do
        write_test_file(CoreCaskTap.instance.new_cask_path("test"), <<~RUBY)
          cask "test" do
            version "1.2.3"
            sha256 "#{"a" * 64}"

            url "https://brew.sh/test-\#{version}.dmg"
          end
        RUBY
      end

      let!(:original) { cask_path.read }

      let(:directory) { mktmpdir }

      let!(:command) do
        described_class.new([
          "--write-pr-to=#{directory}", "--no-audit", "--no-style", "--version=1.2.4", "--sha256=#{"b" * 64}", "test"
        ])
      end

      before do
        allow(CoreCaskTap.instance).to receive_messages(allow_bump?: true, git?: true, git_head: "c" * 40,
                                                        remote_repository: "Homebrew/homebrew-cask", install: nil)
        allow(command.args.named).to receive(:to_casks).and_return([Cask::CaskLoader.from_path(cask_path)])
        allow(command).to receive(:check_pull_requests)
        allow(GitHub).to receive(:too_many_open_prs?).and_return(false)
      end

      it "exports a pull request proposal and restores the checkout", :aggregate_failures do
        expect(Homebrew::Bump).not_to receive(:create_pr)

        command.run

        expect([JSON.parse((directory/"test.json").read), cask_path.read]).to eq([{
          "base"    => "c" * 40,
          "version" => "1.2.4",
          "title"   => "test 1.2.4",
          "body"    => "Created with `brew bump-cask-pr`.",
          "casks"   => { "test" => original.sub("1.2.3", "1.2.4").sub("a" * 64, "b" * 64) },
        }, original])
      end
    end

    context "with a cask in the official cask tap" do
      let(:cask_path) do
        write_test_file(CoreCaskTap.instance.new_cask_path("test"), <<~RUBY)
          cask "test" do
            version "1.2.3,4"
            sha256 "#{"a" * 64}"

            url "https://brew.sh/test-\#{version}.dmg"
          end
        RUBY
      end

      let!(:original) { cask_path.read }

      def new_sha256 = "b" * 64
      def pull_request_url = "https://github.com/Homebrew/homebrew-cask/pull/1"

      def bump_command(*flags)
        CoreCaskTap.instance.clear_cache
        described_class.new([*flags, "test"])
      end

      # `$CHILD_STATUS` is only set by a real child process.
      def expect_brew_command(command, *args, succeed: true)
        expect(command).to receive(:system).with(HOMEBREW_BREW_FILE.to_s, *args).ordered do
          Kernel.system(succeed ? "true" : "false")
        end
      end

      before do
        allow(CoreCaskTap.instance).to receive_messages(allow_bump?: true, git?: true, git_head: "c" * 40,
                                                        remote_repository: "Homebrew/homebrew-cask")
        allow(GitHub).to receive_messages(too_many_open_prs?: false, check_for_duplicate_pull_requests: nil)
      end

      it "installs the cask tap once before giving up on an unavailable cask", :aggregate_failures do
        command = described_class.new(["--version=1.2.4", "missing"])
        expect(CoreCaskTap.instance).to receive(:install).with(force: true).once

        expect { command.run }.to raise_error(Cask::CaskUnavailableError)
      end

      it "refuses to bump when too many pull requests are open" do
        allow(GitHub).to receive(:too_many_open_prs?).and_return(true)

        expect { bump_command("--version=1.2.4").run }
          .to output(/You have too many PRs open: close or merge some first!/).to_stderr
          .and raise_error(SystemExit)
      end

      it "refuses to bump when the tap has no remote repository" do
        allow(CoreCaskTap.instance).to receive(:remote_repository).and_return(nil)

        expect { bump_command("--version=1.2.4").run }
          .to output(%r{homebrew/cask tap does not have a remote repository!}).to_stderr
          .and raise_error(SystemExit)
      end

      it "checks for open pull requests for the cask, then any pull request for the new version",
         :aggregate_failures do
        file = "Casks/t/test.rb"
        expect(GitHub).to receive(:check_for_duplicate_pull_requests)
          .with("test", "Homebrew/homebrew-cask", state: "open", file:, quiet: false, official_tap: true)
          .ordered
        expect(GitHub).to receive(:check_for_duplicate_pull_requests)
          .with("test", "Homebrew/homebrew-cask", version: "1.2.4", file:, quiet: false, official_tap: true)
          .ordered

        bump_command("--write-pr-to=#{mktmpdir}", "--no-audit", "--no-style", "--version=1.2.4,5",
                     "--sha256=#{new_sha256}").run
      end

      it "keeps the full version in the title when only the part after the comma changes" do
        directory = mktmpdir

        bump_command("--write-pr-to=#{directory}", "--no-audit", "--no-style", "--version=1.2.3,5",
                     "--sha256=#{new_sha256}").run

        expect(JSON.parse((directory/"test.json").read)).to include("title" => "test 1.2.3,5")
      end

      it "replaces the URL along with the version when given a new URL", :aggregate_failures do
        new_url = "https://brew.sh/downloads/test.dmg"

        expect do
          bump_command("--write-only", "--no-audit", "--no-style", "--url=#{new_url}", "--version=1.2.4",
                       "--sha256=#{new_sha256}").run
        end.to output(/Skipping `brew audit`\n.*Skipping `brew style --fix`\n/m).to_stdout
        expect(cask_path.read).to eq <<~RUBY
          cask "test" do
            version "1.2.4"
            sha256 "#{new_sha256}"

            url "#{new_url}"
          end
        RUBY
      end

      it "marks a pull request that only bumps the ARM version", :aggregate_failures do
        expect(Homebrew::Bump).to receive(:create_pr).with(
          having_attributes(pr_title: "test 1.2.4 (arm only)", branch_name: "bump-test-1.2.4-arm-only"),
          dry_run: false, no_fork: false, fork_org: nil, commit: false,
        )

        expect { bump_command("--no-audit", "--no-style", "--version-arm=1.2.4", "--sha256=:no_check").run }
          .to output.to_stdout
      end

      it "marks a pull request that only bumps the Intel version", :aggregate_failures do
        expect(Homebrew::Bump).to receive(:create_pr).with(
          having_attributes(pr_title: "test 1.2.4 (intel only)", branch_name: "bump-test-1.2.4-intel-only"),
          dry_run: false, no_fork: false, fork_org: nil, commit: false,
        )

        expect { bump_command("--no-audit", "--no-style", "--version-intel=1.2.4", "--sha256=:no_check").run }
          .to output.to_stdout
      end

      it "opens the created pull request in the browser", :aggregate_failures do
        allow(Homebrew::Bump).to receive(:create_pr).and_return(pull_request_url)
        expect(Utils::Browser).to receive(:open).with(pull_request_url)

        expect { bump_command("--no-audit", "--no-style", "--version=1.2.4", "--sha256=#{new_sha256}").run }
          .to output.to_stdout
      end

      it "prints the created pull request URL instead of opening it with `--no-browse`", :aggregate_failures do
        allow(Homebrew::Bump).to receive(:create_pr).and_return(pull_request_url)
        expect(Utils::Browser).not_to receive(:open)

        expect do
          bump_command("--no-browse", "--no-audit", "--no-style", "--version=1.2.4", "--sha256=#{new_sha256}").run
        end.to output(/^#{Regexp.escape(pull_request_url)}$/).to_stdout
      end

      it "prints the audit and style commands of an autobump dry run without changing the cask",
         :aggregate_failures do
        ENV["HOMEBREW_TEST_BOT_AUTOBUMP"] = "1"
        allow(Homebrew::Bump).to receive(:create_pr)

        expect { bump_command("--dry-run", "--version=1.2.4", "--sha256=#{new_sha256}").run }
          .to output(<<~EOS).to_stdout
            ==> brew audit --cask --online --fix --skip-style --only=min_os test
            ==> brew audit --cask --online --fix test --except=min_os,rosetta,signing
            ==> brew style --fix test.rb
          EOS
        expect(cask_path.read).to eq(original)
      end

      it "prints that a dry run would skip the audit and style checks when asked to" do
        allow(Homebrew::Bump).to receive(:create_pr)

        expect do
          bump_command("--dry-run", "--no-audit", "--no-style", "--version=1.2.4", "--sha256=#{new_sha256}").run
        end.to output("==> Skipping `brew audit`\n==> Skipping `brew style --fix`\n").to_stdout
      end

      it "fixes `min_os` before auditing an autobump", :aggregate_failures do
        ENV["HOMEBREW_TEST_BOT_AUTOBUMP"] = "1"
        command = bump_command("--write-only", "--no-style", "--version=1.2.4", "--sha256=#{new_sha256}")
        expect_brew_command(command, "audit", "--cask", "--online", "--fix", "--skip-style", "--only=min_os", "test")
        expect_brew_command(command, "audit", "--cask", "--online", "--fix", "test",
                            "--except=min_os,rosetta,signing")

        expect { command.run }.to output(/Skipping `brew style --fix`/).to_stdout
      end

      it "restores the cask and fails when the audit fails", :aggregate_failures do
        command = bump_command("--write-only", "--no-style", "--version=1.2.4", "--sha256=#{new_sha256}")
        expect_brew_command(command, "audit", "--cask", "--online", "--fix", "test", "--except=", succeed: false)

        expect { command.run }.to output(/`brew audit` failed!/).to_stderr.and raise_error(SystemExit)
        expect(cask_path.read).to eq(original)
      end

      it "restores the cask and fails when the style check fails", :aggregate_failures do
        command = bump_command("--write-only", "--no-audit", "--version=1.2.4", "--sha256=#{new_sha256}")
        expect_brew_command(command, "style", "--fix", cask_path.to_s, succeed: false)

        expect { command.run }
          .to output(/`brew style --fix` failed!/).to_stderr
          .and output(/Skipping `brew audit`/).to_stdout
          .and raise_error(SystemExit)
        expect(cask_path.read).to eq(original)
      end
    end

    context "with a cask disabled only on the current architecture" do
      let(:cask_path) { CoreCaskTap.instance.new_cask_path("test") }

      before do
        cask_path.dirname.mkpath
        architecture = Hardware::CPU.arm? ? "arm" : "intel"
        cask_path.write <<~RUBY
          cask "test" do
            version "1.2.3"
            sha256 :no_check

            on_#{architecture} do
              disable! date: "2020-01-01", because: :unmaintained
            end
          end
        RUBY
        cask = Cask::CaskLoader.from_path(cask_path)
        command = described_class.new([
          "--write-only", "--no-audit", "--no-style", "--version=1.2.4", "--sha256=:no_check", "test"
        ])

        allow(CoreCaskTap.instance).to receive_messages(allow_bump?: true, git?: true,
                                                        remote_repository: "Homebrew/homebrew-cask", install: nil)
        allow(command.args.named).to receive(:to_casks).and_return([cask])

        command.run
      end

      it "updates the cask" do
        expect(Cask::CaskLoader.from_path(cask_path).version.to_s).to eq("1.2.4")
      end
    end

    context "with a cask disabled only on the current OS" do
      let(:cask_path) { CoreCaskTap.instance.new_cask_path("test") }

      before do
        cask_path.dirname.mkpath
        platform = OS.mac? ? "macos" : "linux"
        cask_path.write <<~RUBY
          cask "test" do
            version "1.2.3"
            sha256 :no_check

            on_#{platform} do
              disable! date: "2020-01-01", because: :unmaintained
            end
          end
        RUBY
        cask = Cask::CaskLoader.from_path(cask_path)
        command = described_class.new([
          "--write-only", "--no-audit", "--no-style", "--version=1.2.4", "--sha256=:no_check", "test"
        ])

        allow(CoreCaskTap.instance).to receive_messages(allow_bump?: true, git?: true,
                                                        remote_repository: "Homebrew/homebrew-cask", install: nil)
        allow(command.args.named).to receive(:to_casks).and_return([cask])

        command.run
      end

      it "updates the cask" do
        expect(Cask::CaskLoader.from_path(cask_path).version.to_s).to eq("1.2.4")
      end
    end
  end

  describe "::generate_system_options" do
    # We simulate a macOS version older than the newest, as the method will use
    # the host macOS version instead of the default (the newest macOS version).
    let(:c_on_system) do
      Cask::Cask.new("test-on-system") do
        os macos: "darwin", linux: "linux"

        version "0.0.1,2"

        url "https://brew.sh/test-0.0.1.dmg"
        name "Test"
        desc "Test cask"
        homepage "https://brew.sh"
      end
    end
    let(:new_version) { Homebrew::BumpVersionParser.new(general: "1.2.3") }

    def older_macos = :big_sur

    def os_arch_options(cask, new_version)
      bump_cask_pr.generate_system_options(cask, new_version).map { |os, arch, _, _| [os, arch] }
    end

    context "when cask does not have on_system blocks/calls or `depends_on arch`" do
      it "returns an array only including macOS/ARM", :aggregate_failures do
        Homebrew::SimulateSystem.with(os: :linux) do
          expect(os_arch_options(c, new_version))
            .to eq([[newest_macos, :arm]])
        end

        Homebrew::SimulateSystem.with(os: older_macos) do
          expect(os_arch_options(c, new_version))
            .to eq([[older_macos, :arm]])
        end
      end
    end

    context "when cask does not have on_system blocks/calls but has `depends_on arch`" do
      let(:c_depends_on_intel) do
        Cask::Cask.new("test-depends-on-intel") do
          version "0.0.1,2"

          url "https://brew.sh/test-0.0.1.dmg"
          name "Test"
          desc "Test cask"
          homepage "https://brew.sh"

          depends_on arch: :x86_64
        end
      end

      it "returns an array only including macOS/`depends_on arch` value", :aggregate_failures do
        Homebrew::SimulateSystem.with(os: :linux, arch: :arm) do
          expect(os_arch_options(c_depends_on_intel, new_version))
            .to eq([[newest_macos, :intel]])
        end

        Homebrew::SimulateSystem.with(os: older_macos, arch: :arm) do
          expect(os_arch_options(c_depends_on_intel, new_version))
            .to eq([[older_macos, :intel]])
        end
      end
    end

    context "when cask has on_system blocks/calls but does not have `depends_on arch`" do
      it "returns an array with combinations of `OnSystem::BASE_OS_OPTIONS` and `OnSystem::ARCH_OPTIONS`",
         :aggregate_failures do
        Homebrew::SimulateSystem.with(os: :linux) do
          expect(os_arch_options(c_on_system, new_version))
            .to eq([
              [newest_macos, :intel],
              [newest_macos, :arm],
              [:linux, :intel],
              [:linux, :arm],
            ])
        end

        Homebrew::SimulateSystem.with(os: older_macos) do
          expect(os_arch_options(c_on_system, new_version))
            .to eq([
              [older_macos, :intel],
              [older_macos, :arm],
              [:linux, :intel],
              [:linux, :arm],
            ])
        end
      end
    end

    context "when cask has on_system blocks/calls and `depends_on arch`" do
      let(:c_on_system_depends_on_intel) do
        Cask::Cask.new("test-on-system-depends-on-intel") do
          os macos: "darwin", linux: "linux"

          version "0.0.1,2"

          url "https://brew.sh/test-0.0.1.dmg"
          name "Test"
          desc "Test cask"
          homepage "https://brew.sh"

          depends_on arch: :x86_64
        end
      end

      it "returns an array with combinations of `OnSystem::BASE_OS_OPTIONS` and `OnSystem::ARCH_OPTIONS`",
         :aggregate_failures do
        Homebrew::SimulateSystem.with(os: :linux, arch: :arm) do
          expect(os_arch_options(c_on_system_depends_on_intel, new_version))
            .to eq([
              [newest_macos, :intel],
              [newest_macos, :arm],
              [:linux, :intel],
              [:linux, :arm],
            ])
        end

        Homebrew::SimulateSystem.with(os: older_macos, arch: :arm) do
          expect(os_arch_options(c_on_system_depends_on_intel, new_version))
            .to eq([
              [older_macos, :intel],
              [older_macos, :arm],
              [:linux, :intel],
              [:linux, :arm],
            ])
        end
      end
    end

    context "when cask has `depends_on arch` scoped to an `on_os` block" do
      let(:scoped_cask) do
        Cask::Cask.new("test-on-macos-scoped-depends-on-arm") do
          os macos: "darwin", linux: "linux"

          version "0.0.1,2"

          url "https://brew.sh/test-0.0.1.dmg"
          name "Test"
          desc "Test cask"
          homepage "https://brew.sh"

          on_macos { depends_on arch: :arm64 }
        end
      end

      it "returns all arch combinations for `OnSystem::BASE_OS_OPTIONS`", :aggregate_failures do
        Homebrew::SimulateSystem.with(os: older_macos, arch: :arm) do
          expect(scoped_cask.depends_on.arch).to eq([{ type: :arm, bits: 64 }])
          expect(os_arch_options(scoped_cask, new_version)).to eq([
            [older_macos, :intel],
            [older_macos, :arm],
            [:linux, :intel],
            [:linux, :arm],
          ])
        end
      end
    end

    context "when cask versions target individual platforms" do
      it "includes the base system and version field" do
        new_version = Homebrew::BumpVersionParser.new(linux_intel: "1.2.3")
        expect(bump_cask_pr.generate_system_options(c_on_system, new_version))
          .to eq([[:linux, :intel, :linux, :linux_intel]])
      end

      it "returns only the selected operating system and architecture combinations" do
        Homebrew::SimulateSystem.with(os: older_macos) do
          versions = {
            arm:         Homebrew::BumpVersionParser.new(arm: "1.2.3"),
            intel:       Homebrew::BumpVersionParser.new(intel: "1.2.3"),
            linux_arm:   Homebrew::BumpVersionParser.new(linux_arm: "1.2.3"),
            linux_intel: Homebrew::BumpVersionParser.new(linux_intel: "1.2.3"),
          }

          expect(versions.transform_values { |version| os_arch_options(c_on_system, version) })
            .to eq({
              arm:         [[older_macos, :arm]],
              intel:       [[older_macos, :intel]],
              linux_arm:   [[:linux, :arm]],
              linux_intel: [[:linux, :intel]],
            })
        end
      end
    end

    context "when cask has macOS architecture-specific versions" do
      let(:c_arm_intel) do
        Cask::Cask.new("test") do
          on_arm do
            version "0.0.2,3"
          end
          on_intel do
            version "0.0.1,2"
          end

          url "https://brew.sh/test-#{version}.dmg"
          name "Test"
          desc "Test cask"
          homepage "https://brew.sh"
        end
      end

      def new_version_arm = Homebrew::BumpVersionParser.new(arm: "1.2.3")
      def new_version_intel = Homebrew::BumpVersionParser.new(intel: "1.2.3")
      def new_version_arm_intel = Homebrew::BumpVersionParser.new(arm: "1.2.3", intel: "1.2.2")
      def new_version_intel_arm = Homebrew::BumpVersionParser.new(arm: "1.2.2", intel: "1.2.3")

      def expect_selected_architectures(macos)
        expect(os_arch_options(c_arm_intel, new_version_arm)).to eq([[macos, :arm]])
        expect(os_arch_options(c_arm_intel, new_version_intel)).to eq([[macos, :intel]])
        expect(os_arch_options(c_arm_intel, new_version_arm_intel)).to eq([
          [macos, :arm],
          [macos, :intel],
        ])
        expect(os_arch_options(c_arm_intel, new_version_intel_arm)).to eq([
          [macos, :intel],
          [macos, :arm],
        ])
      end

      it "returns only the selected macOS architectures", :aggregate_failures do
        Homebrew::SimulateSystem.with(os: :linux) { expect_selected_architectures(newest_macos) }
        Homebrew::SimulateSystem.with(os: older_macos) { expect_selected_architectures(older_macos) }
      end
    end
  end

  describe "#replace_cask_stanza_value" do
    let(:contents) do
      <<~RUBY
        cask "foo" do
          arch arm: "Apple", intel: "Intel"

          version "1.0"
          sha256 arm:   "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
                 intel: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

          url "https://brew.sh/foo-\#{version}.dmg"
          name "Foo"
        end
      RUBY
    end

    before do
      Utils::GemSetup.install_bundler_gems!(groups: ["ast"])
      require "utils/ast"
    end

    it "is idempotent when the replacement has already been applied", :aggregate_failures do
      bumped = bump_cask_pr.replace_cask_stanza_value(contents, :version, "1.0", "2.0")
      expect(bumped).to include('version "2.0"')
      expect { bump_cask_pr.replace_cask_stanza_value(bumped, :version, "1.0", "2.0") }
        .not_to raise_error
    end

    it "raises when the stanza is missing entirely" do
      expect { bump_cask_pr.replace_cask_stanza_value(contents, :version, "9.9", "2.0") }
        .to raise_error(/Could not find 'version' stanza/)
    end
  end

  it "keeps the version unchanged for an unsupported system" do
    allow(c).to receive(:supports_linux?).and_return(false)
    tag = Utils::Bottles::Tag.from_symbol(:arm64_linux)
    version = Homebrew::BumpVersionParser.new(general: "2.0")

    expect(bump_cask_pr.bump_for_tag("original", c, c, tag, system: :linux, version_type: :general,
                                      new_version: version, new_hash: nil)).to eq("original")
  end

  describe "#replace_version_and_checksum" do
    def old_hash = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    def new_hash = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    def intel_hash = "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"

    before do
      Utils::GemSetup.install_bundler_gems!(groups: ["ast"])
      require "utils/ast"
    end

    def cask_from_contents(contents)
      path = mktmpdir/"foo.rb"
      path.write(contents)
      Homebrew::SimulateSystem.with(os: newest_macos, arch: :arm) do
        Cask::CaskLoader.from_path(path)
      end
    end

    it "loads cask contents with a leading comment when calculating the checksum" do
      contents = <<~RUBY
        # leading comment
        cask "foo" do
          version "1.0"
          sha256 "#{old_hash}"

          url "https://brew.sh/foo-\#{version}.dmg"
          name "Foo"
        end
      RUBY
      cask = cask_from_contents(contents)
      new_version = Homebrew::BumpVersionParser.new(general: "2.0")
      download = mktmpdir/"foo.dmg"
      download.write("download")
      allow(Cask::Download).to receive(:new)
        .and_return(instance_double(Cask::Download, fetch: download))
      allow(Utils::Tar).to receive(:validate_file).with(download)

      expect(bump_cask_pr.replace_version_and_checksum(cask, nil, new_version, contents))
        .to eq <<~RUBY
          # leading comment
          cask "foo" do
            version "2.0"
            sha256 "#{download.sha256}"

            url "https://brew.sh/foo-\#{version}.dmg"
            name "Foo"
          end
        RUBY
    end

    it "splits a root version and single checksum before replacing the ARM values" do
      contents = <<~RUBY
        cask "foo" do
          version "1.0"
          sha256 "#{old_hash}"

          url "https://brew.sh/foo-\#{version}.dmg"
          name "Foo"
        end
      RUBY
      cask = Homebrew::SimulateSystem.with(os: newest_macos, arch: :arm) { cask_from_contents(contents) }
      new_version = Homebrew::BumpVersionParser.new(arm: "2.0")

      expect(bump_cask_pr.replace_version_and_checksum(cask, new_hash, new_version, contents))
        .to eq <<~RUBY
          cask "foo" do
            on_arm do
              version "2.0"
            end
            on_intel do
              version "1.0"
            end
            on_arm do
              sha256 "#{new_hash}"
            end
            on_intel do
              sha256 "#{old_hash}"
            end

            url "https://brew.sh/foo-\#{version}.dmg"
            name "Foo"
          end
        RUBY
    end

    it "splits a root version and keeps top-level architecture checksums" do
      contents = <<~RUBY
        cask "foo" do
          arch arm: "arm", intel: "intel"

          version "1.0"
          sha256 arm:   "#{old_hash}",
                 intel: "#{intel_hash}"

          url "https://brew.sh/foo-\#{arch}-\#{version}.dmg"
          name "Foo"
          depends_on :macos
        end
      RUBY
      cask = Homebrew::SimulateSystem.with(os: newest_macos, arch: :arm) { cask_from_contents(contents) }
      new_version = Homebrew::BumpVersionParser.new(arm: "2.0")

      expect(bump_cask_pr.replace_version_and_checksum(cask, new_hash, new_version, contents))
        .to eq <<~RUBY
          cask "foo" do
            arch arm: "arm", intel: "intel"

            on_arm do
              version "2.0"
            end
            on_intel do
              version "1.0"
            end
            sha256 arm:   "#{new_hash}",
                   intel: "#{intel_hash}"

            url "https://brew.sh/foo-\#{arch}-\#{version}.dmg"
            name "Foo"
            depends_on :macos
          end
        RUBY
    end

    it "splits a root version and leaves top-level no_check checksums" do
      contents = <<~RUBY
        cask "foo" do
          version "1.0"
          sha256 :no_check

          url "https://brew.sh/foo-\#{version}.dmg"
          name "Foo"
        end
      RUBY
      cask = cask_from_contents(contents)
      new_version = Homebrew::BumpVersionParser.new(arm: "2.0")

      expect(bump_cask_pr.replace_version_and_checksum(cask, new_hash, new_version, contents))
        .to eq <<~RUBY
          cask "foo" do
            on_arm do
              version "2.0"
            end
            on_intel do
              version "1.0"
            end
            sha256 :no_check

            url "https://brew.sh/foo-\#{version}.dmg"
            name "Foo"
          end
        RUBY
    end

    it "splits root version and checksum stanzas when new versions differ by architecture" do
      contents = <<~RUBY
        cask "foo" do
          version "1.0"
          sha256 "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

          url "https://brew.sh/foo-\#{version}.dmg"
          name "Foo"
        end
      RUBY
      cask = cask_from_contents(contents)
      new_version = Homebrew::BumpVersionParser.new(arm: "2.0", intel: "1.5")

      expect(
        bump_cask_pr.replace_version_and_checksum(cask, :no_check, new_version, contents),
      ).to eq <<~RUBY
        cask "foo" do
          on_arm do
            version "2.0"
          end
          on_intel do
            version "1.5"
          end
          on_arm do
            sha256 :no_check
          end
          on_intel do
            sha256 :no_check
          end

          url "https://brew.sh/foo-\#{version}.dmg"
          name "Foo"
        end
      RUBY
    end

    it "only updates matching version and checksum stanzas inside the target architecture block" do
      contents = <<~RUBY
        cask "foo" do
          on_arm do
            version "1.0"
            sha256 "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
          end

          on_intel do
            version "1.0"
            sha256 "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
          end

          url "https://brew.sh/foo-\#{version}.dmg"
          name "Foo"
        end
      RUBY
      cask = cask_from_contents(contents)
      new_version = Homebrew::BumpVersionParser.new(arm: "2.0")

      expect(
        bump_cask_pr.replace_version_and_checksum(cask, :no_check, new_version, contents),
      ).to eq <<~RUBY
        cask "foo" do
          on_arm do
            version "2.0"
            sha256 :no_check
          end

          on_intel do
            version "1.0"
            sha256 "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
          end

          url "https://brew.sh/foo-\#{version}.dmg"
          name "Foo"
        end
      RUBY
    end

    it "updates arch-specific version and no_check checksum stanzas when new version is general" do
      contents = <<~RUBY
        cask "foo" do
          on_arm do
            version "1.0"
            sha256 :no_check
          end

          on_intel do
            version "1.5"
            sha256 :no_check
          end

          url "https://brew.sh/foo-\#{version}.dmg"
          name "Foo"
        end
      RUBY
      cask = cask_from_contents(contents)
      new_version = Homebrew::BumpVersionParser.new(general: "2.0")

      expect(
        bump_cask_pr.replace_version_and_checksum(cask, new_hash, new_version, contents),
      ).to eq <<~RUBY
        cask "foo" do
          on_arm do
            version "2.0"
            sha256 "#{new_hash}"
          end

          on_intel do
            version "2.0"
            sha256 "#{new_hash}"
          end

          url "https://brew.sh/foo-\#{version}.dmg"
          name "Foo"
        end
      RUBY
    end

    it "updates only the selected operating system version" do
      contents = <<~RUBY
        cask "foo" do
          arch arm: "arm64", intel: "x64"
          os macos: "macos", linux: "linux"

          on_macos do
            version "1.0"
            sha256 "#{old_hash}"

            app "Foo.app"
          end
          on_linux do
            version "1.5"
            sha256 "#{intel_hash}"

            depends_on arch: :x86_64

            binary "foo"
          end

          url "https://brew.sh/foo-\#{os}-\#{arch}-\#{version}.zip"
          name "Foo"
        end
      RUBY
      cask = cask_from_contents(contents)
      new_version = Homebrew::BumpVersionParser.new(arm: "2.0", intel: "2.0")

      expect(
        bump_cask_pr.replace_version_and_checksum(cask, :no_check, new_version, contents),
      ).to eq <<~RUBY
        cask "foo" do
          arch arm: "arm64", intel: "x64"
          os macos: "macos", linux: "linux"

          on_macos do
            version "2.0"
            sha256 :no_check

            app "Foo.app"
          end
          on_linux do
            version "1.5"
            sha256 "#{intel_hash}"

            depends_on arch: :x86_64

            binary "foo"
          end

          url "https://brew.sh/foo-\#{os}-\#{arch}-\#{version}.zip"
          name "Foo"
        end
      RUBY
    end

    it "requires depends_on arch when a checksum is missing" do
      contents = <<~RUBY
        cask "foo" do
          arch arm: "arm64", intel: "x64"
          os macos: "macos", linux: "linux"

          version "1.0"
          sha256 arm:          "#{old_hash}",
                 arm64_linux:  "#{new_hash}",
                 x86_64_linux: "#{intel_hash}"

          url "https://brew.sh/foo-\#{os}-\#{arch}-\#{version}.zip"
          name "Foo"

          on_macos do
            app "Foo.app"
          end
          on_linux do
            binary "foo"
          end
        end
      RUBY
      cask = cask_from_contents(contents)
      new_version = Homebrew::BumpVersionParser.new(general: "2.0")
      allow(Cask::Download).to receive(:new) { raise "download attempted" }

      expect do
        bump_cask_pr.replace_version_and_checksum(cask, nil, new_version, contents)
      end.to raise_error(Cask::CaskError, /No checksum.*`depends_on arch:`/)
    end

    it "refuses a cell bump when the version stanza spans operating systems" do
      contents = <<~RUBY
        cask "foo" do
          on_arm do
            version "1.0"
            sha256 "#{old_hash}"
          end
          on_intel do
            version "1.0"
            sha256 "#{intel_hash}"
          end
          on_macos do
            app "Foo.app"
          end
          on_linux do
            binary "foo"
          end

          url "https://brew.sh/foo-\#{version}.zip"
          name "Foo"
        end
      RUBY
      cask = cask_from_contents(contents)
      new_version = Homebrew::BumpVersionParser.new(arm: "2.0")

      expect do
        bump_cask_pr.replace_version_and_checksum(cask, :no_check, new_version, contents)
      end.to raise_error(Cask::CaskError, /shared across operating systems/)
    end

    context "when a root version stanza is shared across operating systems" do
      def shared_version_cask
        <<~RUBY
          cask "foo" do
            version "1.0"
            sha256 "#{old_hash}"

            on_macos do
              app "Foo.app"
            end
            on_linux do
              binary "foo"
            end

            url "https://brew.sh/foo-\#{version}.zip"
            name "Foo"
          end
        RUBY
      end

      it "refuses an architecture bump" do
        new_version = Homebrew::BumpVersionParser.new(arm: "2.0")

        expect do
          bump_cask_pr.replace_version_and_checksum(cask_from_contents(shared_version_cask), :no_check, new_version,
                                                    shared_version_cask)
        end.to raise_error(Cask::CaskError, /require existing platform-scoped `version` stanzas/)
      end

      it "refuses a Linux bump" do
        new_version = Homebrew::BumpVersionParser.new(linux_intel: "2.0")

        expect do
          bump_cask_pr.replace_version_and_checksum(cask_from_contents(shared_version_cask), :no_check, new_version,
                                                    shared_version_cask)
        end.to raise_error(Cask::CaskError, /require existing platform-scoped `version` stanzas/)
      end
    end

    it "calculates a checksum for the download of each language" do
      contents = <<~RUBY
        cask "foo" do
          version "1.0"

          language "en", default: true do
            sha256 "#{old_hash}"
            "en"
          end
          language "de" do
            sha256 "#{intel_hash}"
            "de"
          end

          url "https://brew.sh/foo-\#{language}-\#{version}.dmg"
          name "Foo"
        end
      RUBY
      new_version = Homebrew::BumpVersionParser.new(general: "2.0")
      downloads = mktmpdir
      allow(Cask::Download).to receive(:new) do |language_cask|
        filename = File.basename(language_cask.url.to_s)
        instance_double(Cask::Download, fetch: write_test_file(downloads/filename, filename))
      end
      allow(Utils::Tar).to receive(:validate_file)

      expect(bump_cask_pr.replace_version_and_checksum(cask_from_contents(contents), nil, new_version, contents))
        .to eq <<~RUBY
          cask "foo" do
            version "2.0"

            language "en", default: true do
              sha256 "#{Digest::SHA256.hexdigest("foo-en-2.0.dmg")}"
              "en"
            end
            language "de" do
              sha256 "#{Digest::SHA256.hexdigest("foo-de-2.0.dmg")}"
              "de"
            end

            url "https://brew.sh/foo-\#{language}-\#{version}.dmg"
            name "Foo"
          end
        RUBY
    end

    it "leaves nested architecture stanzas unchanged when matching values could be replaced globally" do
      contents = <<~RUBY
        cask "foo" do
          on_macos do
            on_arm do
              version "1.0"
              sha256 "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
            end

            on_intel do
              version "1.0"
              sha256 "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
            end
          end

          url "https://brew.sh/foo-\#{version}.dmg"
          name "Foo"
        end
      RUBY
      cask = cask_from_contents(contents)
      new_version = Homebrew::BumpVersionParser.new(arm: "2.0")

      expect(
        bump_cask_pr.replace_version_and_checksum(cask, :no_check, new_version, contents),
      ).to eq(contents)
    end
  end

  describe "::check_throttle" do
    let(:c_throttle) do
      Cask::Cask.new("throttle-test") do
        version "1.2.3"

        url "https://brew.sh/test-#{version}.dmg"
        name "Test"
        desc "Test cask"
        homepage "https://brew.sh"

        livecheck do
          throttle 5
        end
      end
    end
    let(:new_version) { Homebrew::BumpVersionParser.new(general: "1.2.5") }
    let(:tap) { Tap.fetch("test", "tap") }

    context "when cask is not in a tap" do
      it "outputs nothing" do
        expect { bump_cask_pr.check_throttle(c, new_version:) }.not_to output.to_stderr
      end
    end

    context "when a livecheck throttle value isn't present" do
      it "does not throttle" do
        allow(c).to receive(:tap).and_return(tap)
        expect { bump_cask_pr.check_throttle(c, new_version:) }.not_to output.to_stderr
      end
    end

    context "when new_version has no version values" do
      let(:empty_version) do
        version = new_version.clone
        version.remove_instance_variable(:@general)
        version
      end

      it "does not throttle" do
        allow(c_throttle).to receive(:tap).and_return(tap)
        expect do
          bump_cask_pr.check_throttle(c_throttle, new_version: empty_version)
        end.not_to output.to_stderr
      end
    end

    context "when patch version is a multiple of throttle_rate" do
      it "does not throttle" do
        allow(c_throttle).to receive(:tap).and_return(tap)
        expect do
          bump_cask_pr.check_throttle(c_throttle, new_version:)
        end.not_to output.to_stderr
      end
    end

    context "when patch version is not a multiple of throttle_rate" do
      it "throttles version" do
        allow(c_throttle).to receive(:tap).and_return(tap)
        expect do
          bump_cask_pr.check_throttle(c_throttle, new_version: Homebrew::BumpVersionParser.new(general: "1.2.4"))
        rescue SystemExit
          next
        end.to output("Error: throttle-test should only be updated every 5 releases on multiples of 5\n").to_stderr
      end
    end

    shared_context "when only throttle days is set" do
      let(:c_throttle_days) do
        Cask::Cask.new("throttle-days-test") do
          version "1.2.3"

          url "https://brew.sh/test-#{version}.dmg"
          name "Test"
          desc "Test cask"
          homepage "https://brew.sh"

          livecheck do
            throttle days: 1
          end
        end
      end
    end

    context "when only throttle days is set" do
      include_context "when only throttle days is set"

      before do
        allow(c_throttle_days).to receive(:tap).and_return(tap)
      end

      it "does not throttle when throttle interval has elapsed" do
        allow(Homebrew::Livecheck).to receive(:throttle_interval_elapsed?).and_return(true)

        expect do
          bump_cask_pr.check_throttle(c_throttle_days, new_version:)
        end.not_to output.to_stderr
      end
    end

    context "when only throttle days is set and throttle interval has not elapsed" do
      include_context "when only throttle days is set"

      before do
        allow(c_throttle_days).to receive(:tap).and_return(tap)

        allow(Homebrew::Livecheck).to receive(:throttle_interval_elapsed?).and_return(false)
      end

      it "throttles version" do
        expect do
          bump_cask_pr.check_throttle(c_throttle_days, new_version:)
        rescue SystemExit
          next
        end.to output("Error: throttle-days-test should only be updated every 1 day\n").to_stderr
      end
    end
  end

  it "rejects a malformed download URL before editing the cask" do
    cmd = described_class.new(["--url=bad url", "basic-cask"])
    expect { cmd.new_download_url }.to raise_error(UsageError, /`--url` is not valid/)
  end
end
