# typed: strict
# frozen_string_literal: true

require "dev-cmd/test-bot"

RSpec.describe Homebrew::TestBot do
  describe "::run!", :trust_store do
    sig { returns(Tap) }
    let(:tap) do
      tap = Tap.fetch("thirdparty", "foo")
      tap.path.mkpath
      tap
    end

    before do
      allow(Utils).to receive(:safe_popen_read).and_return("revision")
      allow(Homebrew::TestBot::TestRunner).to receive(:run!).and_return(true)
    end

    after do
      Homebrew::Trust.clear!(:tap)
      FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"thirdparty"
    end

    it "refuses to clean up from the Homebrew prefix" do
      args = Homebrew::Cmd::TestBotCmd.new(["--cleanup"]).args

      expect { HOMEBREW_PREFIX.cd { described_class.run!(args) } }
        .to raise_error(UsageError, /cannot use --cleanup from HOMEBREW_PREFIX/)
    end

    it "disables installing from the API when testing the core tap" do
      ENV.delete("HOMEBREW_NO_INSTALL_FROM_API")
      args = Homebrew::Cmd::TestBotCmd.new(["--tap=homebrew/core"]).args

      mktmpdir.cd { described_class.run!(args) }

      expect(ENV.fetch("HOMEBREW_NO_INSTALL_FROM_API", nil)).to eq("1")
    end

    it "taps a tap that is not installed" do
      args = Homebrew::Cmd::TestBotCmd.new(["--tap=thirdparty/missing"]).args

      expect(SystemCommand).to receive(:safe_system).with("brew", "tap", "thirdparty/missing")

      mktmpdir.cd { described_class.run!(args) }
    end

    context "with a shallow tap clone" do
      sig { returns(Homebrew::Cmd::TestBotCmd::Args) }
      def args = Homebrew::Cmd::TestBotCmd.new(["--tap=#{tap.name}"]).args

      before { FileUtils.touch (tap.path/".git").tap(&:mkpath)/"shallow" }

      it "fetches the full history" do
        expect(SystemCommand).to receive(:quiet_system)
          .with(Homebrew::TestBot::GIT, "-C", tap.path, "fetch", "--unshallow")
          .and_return(true)

        mktmpdir.cd { described_class.run!(args) }
      end

      it "fails when the full history cannot be fetched" do
        allow(SystemCommand).to receive(:quiet_system).and_return(false)

        expect { mktmpdir.cd { described_class.run!(args) } }.to raise_error(an_instance_of(RuntimeError))
      end
    end

    context "with an earlier failure" do
      before { Homebrew.failed = true }

      it "trusts the tap and preserves the failure when tests pass", :aggregate_failures do
        args = Homebrew::Cmd::TestBotCmd.new(["--tap=#{tap.name}"]).args
        expect { mktmpdir.cd { described_class.run!(args) } }.to output(%r{==> Trusted tap: thirdparty/foo}).to_stdout
        expect(Homebrew::Trust.trusted?(:tap, "thirdparty/foo")).to be(true)
        expect(Homebrew).to have_failed
      end
    end

    context "with a custom-remote third-party tap" do
      sig { returns(Tap) }
      let(:test_tap) { Tap.fetch("thirdparty", "custom") }

      before do
        test_tap.path.mkpath
        system "git", "-C", test_tap.path.to_s, "init"
        system "git", "-C", test_tap.path.to_s, "remote", "add", "origin", "https://gitlab.com/other/repo"
      end

      it "trusts the tap by its remote URL" do
        args = Homebrew::Cmd::TestBotCmd.new(["--tap=#{test_tap.name}"]).args

        mktmpdir.cd do
          described_class.run!(args)
          expect(Homebrew::Trust.trusted_tap?(test_tap)).to be(true)
        end
      end
    end

    context "with a local run" do
      sig { returns(Pathname) }
      subject(:workdir) { mktmpdir }

      sig { returns(Pathname) }
      def trust_file = workdir/"home/.homebrew/trust.json"

      before do
        ENV["HOMEBREW_USER_CONFIG_HOME"] = "#{workdir}/original/.homebrew"
        ENV["HOME"] = "#{workdir}/original"
        ENV["XDG_CONFIG_HOME"] = "#{workdir}/xdg"
      end

      sig { returns(Integer) }
      let!(:old_umask) { File.umask(0002) }

      after { File.umask(old_umask) if old_umask }

      it "trusts a third-party tap in the test-bot config home", :aggregate_failures do
        args = Homebrew::Cmd::TestBotCmd.new(["--local", "--tap=#{tap.name}"]).args
        expect { workdir.cd { described_class.run!(args) } }.to output(%r{==> Trusted tap: thirdparty/foo}).to_stdout
        expect(trust_file).to exist
        expect(trust_file.dirname.stat.mode & 0777).to eq(0700)
        expect(JSON.parse(trust_file.read).fetch("trustedtaps")).to include("thirdparty/foo")
      end
    end
  end

  describe "::resolve_test_tap" do
    after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"thirdparty" }

    it "uses the tap containing the working directory without a GitHub repository" do
      ENV.delete("GITHUB_REPOSITORY")
      tap = Tap.fetch("thirdparty", "foo")
      tap.path.mkpath

      tap.path.cd { expect(described_class.resolve_test_tap).to eq(tap) }
    end

    test_each_hash({
      "https://github.com/Homebrew/homebrew-core.git" => "homebrew/core",
      "thirdparty/homebrew-foo"                       => "thirdparty/foo",
    }) do |github_repository, tap_name|
      it "resolves the GitHub repository #{github_repository} to the tap #{tap_name}" do
        ENV["GITHUB_REPOSITORY"] = github_repository

        expect(described_class.resolve_test_tap&.name).to eq(tap_name)
      end
    end

    it "ignores a GitHub repository that is not a tap" do
      ENV["GITHUB_REPOSITORY"] = "Homebrew/brew"

      expect(described_class.resolve_test_tap).to be_nil
    end

    it "ignores a GitHub repository whose tap cannot be fetched" do
      ENV["GITHUB_REPOSITORY"] = "thirdparty/homebrew-foo"
      allow(Tap).to receive(:fetch).with("thirdparty/homebrew-foo").and_raise(Tap::InvalidNameError)

      expect(described_class.resolve_test_tap).to be_nil
    end

    it "does not resolve a multi-line `GITHUB_REPOSITORY` to a tap" do
      ENV["GITHUB_REPOSITORY"] = "thirdparty/homebrew-foo\nbar"

      expect(described_class.resolve_test_tap).to be_nil
    end
  end

  describe "::runner_os_title", :needs_generic_os do
    it "must be implemented for the operating system" do
      expect { described_class.runner_os_title }
        .to raise_error(NotImplementedError, %r{runner_os_title must be implemented in extend/os})
    end
  end

  describe "::runner_os_title_with_arch", :needs_macos do
    it "describes the macOS version and architecture" do
      allow(MacOS).to receive(:version).and_return(MacOSVersion.new("15"))
      allow(Hardware::CPU).to receive(:arm?).and_return(true)

      expect(described_class.runner_os_title_with_arch).to eq("macOS Sequoia (15) on Apple Silicon")
    end
  end
end
