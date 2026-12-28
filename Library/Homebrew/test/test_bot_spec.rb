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
    it "does not resolve a multi-line `GITHUB_REPOSITORY` to a tap" do
      ENV["GITHUB_REPOSITORY"] = "thirdparty/homebrew-foo\nbar"

      expect(described_class.resolve_test_tap).to be_nil
    end
  end
end
