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

    it "trusts a third-party tap and preserves earlier failures when the tests pass", :aggregate_failures do
      args = Homebrew::Cmd::TestBotCmd.new(["--tap=#{tap.name}"]).args
      Homebrew.failed = true

      mktmpdir.cd do
        expect { described_class.run!(args) }.to output(%r{==> Trusted tap: thirdparty/foo}).to_stdout
        expect(Homebrew::Trust.trusted?(:tap, "thirdparty/foo")).to be(true)
        expect(Homebrew).to have_failed
      end
    end

    it "trusts a custom-remote third-party tap by its remote URL" do
      tap = Tap.fetch("thirdparty", "custom")
      tap.path.mkpath
      system "git", "-C", tap.path.to_s, "init"
      system "git", "-C", tap.path.to_s, "remote", "add", "origin", "https://gitlab.com/other/repo"
      args = Homebrew::Cmd::TestBotCmd.new(["--tap=#{tap.name}"]).args

      mktmpdir.cd do
        described_class.run!(args)
        expect(Homebrew::Trust.trusted_tap?(tap)).to be(true)
      end
    end

    it "trusts a third-party tap in the local test-bot config home", :aggregate_failures do
      args = Homebrew::Cmd::TestBotCmd.new(["--local", "--tap=#{tap.name}"]).args

      workdir = mktmpdir
      ENV["HOMEBREW_USER_CONFIG_HOME"] = "#{workdir}/original/.homebrew"
      ENV["HOME"] = "#{workdir}/original"
      ENV["XDG_CONFIG_HOME"] = "#{workdir}/xdg"
      old_umask = File.umask(0002)
      workdir.cd do
        expect { described_class.run!(args) }.to output(%r{==> Trusted tap: thirdparty/foo}).to_stdout

        trust_file = workdir/"home/.homebrew/trust.json"
        expect(trust_file).to exist
        expect(trust_file.dirname.stat.mode & 0777).to eq(0700)
        expect(JSON.parse(trust_file.read).fetch("trustedtaps")).to include("thirdparty/foo")
      end
    ensure
      File.umask(old_umask) if old_umask
    end
  end
end
