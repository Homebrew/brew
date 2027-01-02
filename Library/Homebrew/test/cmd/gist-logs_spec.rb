# typed: true
# frozen_string_literal: true

require "cmd/gist-logs"
require "cmd/shared_examples/args_parse"

RSpec.describe Homebrew::Cmd::GistLogs do
  it_behaves_like "parseable arguments"

  it "loads a Formula's build logs", :integration_test do
    setup_test_formula "testball"

    expect { brew "gist-logs", "testball", "HOMEBREW_TEST_GENERIC_OS" => "1" }
      .to output(/No logs\./).to_stderr
      .and be_a_failure
  end

  describe "#run" do
    subject(:command) { described_class.new(["testball"]) }

    let(:failed_formula) { formula("testball", url: "testball-1.0") }
    let(:outside) { mktmpdir }
    let(:uploaded) { {} }

    before do
      stub_const("HOMEBREW_CACHE", mktmpdir)
      stub_const("HOMEBREW_LOGS", mktmpdir/"logs")
      allow(Formulary).to receive(:resolve).and_return(failed_formula)
      allow(Homebrew::Install).to receive_messages(perform_preinstall_checks_once:   nil,
                                                   perform_build_from_source_checks: nil)
      allow(SystemConfig).to receive(:dump_verbose_config)
      allow(Utils).to receive(:popen_read).and_call_original
      allow(Utils).to receive(:popen_read).with("#{HOMEBREW_PREFIX}/bin/brew", "doctor", err: :out).and_return("")
      allow(GitHub::API).to receive(:credentials_type).and_return(:env_token)
      allow(GitHub).to receive(:create_gist) do |files|
        uploaded.merge!(files.reject { |name, _| name.start_with?("# ", "00.") })
        nil
      end
    end

    context "with logs beside links and a pipe" do
      before do
        write_test_file(failed_formula.logs/"build.log", "build")
        (outside/"marker").write("outside")
        (failed_formula.logs/"file").make_symlink(outside/"marker")
        (failed_formula.logs/"directory").make_symlink(outside)
        File.mkfifo(failed_formula.logs/"pipe")
      end

      it "uploads only the regular file" do
        command.run

        expect(uploaded).to eq("build.log" => { content: "build" })
      end
    end

    it "keeps the relative name of a log in a real subdirectory" do
      write_test_file(failed_formula.logs/"dir/file", "nested")
      command.run

      expect(uploaded).to eq("dir:file" => { content: "nested" })
    end

    it "allows a linked logs root outside the cache" do
      HOMEBREW_LOGS.make_symlink(outside)
      write_test_file(outside/"testball/build.log", "build")
      command.run

      expect(uploaded).to eq("build.log" => { content: "build" })
    end

    it "allows a linked cache root" do
      stub_const("HOMEBREW_CACHE", (mktmpdir/"cache").tap { |path| path.make_symlink(outside) })
      stub_const("HOMEBREW_LOGS", HOMEBREW_CACHE/"logs")
      write_test_file(outside/"logs/testball/build.log", "build")
      command.run

      expect(uploaded).to eq("build.log" => { content: "build" })
    end

    context "with a build log" do
      before { write_test_file(failed_formula.logs/"build.log", "build") }

      it "skips a log that vanishes before it is read" do
        write_test_file(failed_formula.logs/"vanished.log", "vanished")
        allow(File).to receive(:open).and_call_original
        allow(File).to receive(:open).with(failed_formula.logs/"vanished.log", any_args).and_raise(Errno::ENOENT)
        command.run

        expect(uploaded).to eq("build.log" => { content: "build" })
      end

      it "requires a GitHub API token" do
        allow(GitHub::API).to receive(:credentials_type).and_return(:none)

        expect { command.run }.to raise_error(SystemExit)
          .and output(/`brew gist-logs` requires `\$HOMEBREW_GITHUB_API_TOKEN` to be set!/).to_stderr
      end

      it "suggests a token with the gist scope when GitHub does not find the gist endpoint" do
        allow(GitHub).to receive(:create_gist).and_raise(GitHub::API::HTTPNotFoundError.new("Not Found"))

        expect { command.run }.to raise_error(SystemExit)
          .and output(/Your GitHub API token likely doesn't have the `gist` scope\./).to_stderr
      end
    end

    context "when the formula is in a third-party tap" do
      let(:failed_formula) { formula("testball", tap: Tap.fetch("user/repo"), url: "testball-1.0") }

      it "names the tap in the gist" do
        write_test_file(failed_formula.logs/"build.log", "build")
        tap_details = <<~EOS
          Formula: testball
              Tap: user/repo
             Path: #{failed_formula.path}
        EOS
        expect(GitHub).to receive(:create_gist).with(
          hash_including("00.tap.out" => { content: tap_details }),
          "testball (user/repo/testball) on #{OS_VERSION} - Homebrew build logs",
          private: false,
        )

        command.run
      end
    end

    context "without real logs" do
      before do
        allow(GitHub).to receive(:create_gist).and_raise("Unexpected Gist upload")
      end

      it "reports no logs for a linked formula directory" do
        HOMEBREW_LOGS.mkpath
        (outside/"marker").write("outside")
        failed_formula.logs.make_symlink(outside)

        expect { command.run }.to raise_error(SystemExit).and output(/No logs\./).to_stderr
      end

      it "reports no logs for a linked logs root inside the cache" do
        stub_const("HOMEBREW_LOGS", HOMEBREW_CACHE/"logs")
        write_test_file(outside/"testball/marker", "outside")
        HOMEBREW_LOGS.make_symlink(outside)

        expect { command.run }.to raise_error(SystemExit).and output(/No logs\./).to_stderr
      end

      it "reports no logs for a linked intermediate directory inside the cache" do
        stub_const("HOMEBREW_LOGS", HOMEBREW_CACHE/"build/logs")
        write_test_file(outside/"logs/testball/marker", "outside")
        (HOMEBREW_CACHE/"build").make_symlink(outside)

        expect { command.run }.to raise_error(SystemExit).and output(/No logs\./).to_stderr
      end
    end
  end

  describe "--new-issue" do
    subject(:command) { described_class.new(["--new-issue", "testball"]) }

    let(:failed_formula) do
      formula("testball", url: "testball-1.0")
    end

    before do
      allow(Formulary).to receive(:resolve).and_return(failed_formula)
      allow(Homebrew::Install).to receive_messages(perform_preinstall_checks_once:   nil,
                                                   perform_build_from_source_checks: nil)
      allow(Homebrew::Diagnostic).to receive(:support_tiers).and_return([])
      allow(Homebrew::Diagnostic::Checks).to receive(:new)
        .and_return(instance_double(Homebrew::Diagnostic::Checks, build_error_checks: []))
      allow(OS).to receive(:third_party_homebrew).and_return(nil)
      stub_const("OS::ISSUES_URL", "https://docs.brew.sh/Troubleshooting")
    end

    it "declines an automatic issue for a deprecated formula before uploading logs" do
      allow(failed_formula).to receive(:deprecated?).and_return(true)
      expect { command.run }.to raise_error(SystemExit)
        .and output(/Please do not file Homebrew issues for problems specific to Tier 3/).to_stderr
    end

    context "with a HEAD keg and stable bottle build logs" do
      before do
        failed_formula.path.dirname.mkpath
        failed_formula.path.write <<~RUBY
          class Testball < Formula
            url "https://example.com/testball-1.0.tar.gz"
            head "https://example.com/testball.git"
          end
        RUBY
        keg = failed_formula.rack/"HEAD-abcdef"
        keg.mkpath
        tab = Tab.empty
        tab.tabfile = keg/AbstractTab::FILENAME
        tab.source["spec"] = "head"
        tab.write
        failed_formula.logs.mkpath
        failed_formula.build_options_log.write("testball --build-bottle --build-from-source HOMEBREW_DEVELOPER=1")
      end

      it "can open an issue for a developer's stable bottle build when a HEAD keg is installed", :no_api do
        ENV.delete("HOMEBREW_DEVELOPER")
        allow(Formulary).to receive(:resolve).and_call_original
        allow(SystemConfig).to receive(:dump_verbose_config)
        allow(Utils).to receive(:popen_read).and_call_original
        allow(Utils).to receive(:popen_read).with("#{HOMEBREW_PREFIX}/bin/brew", "doctor", err: :out).and_return("")
        allow(GitHub::API).to receive(:credentials_type).and_return(:env_token)
        allow(GitHub).to receive(:create_gist).and_return("https://example.com/gist")

        expect(GitHub).to receive(:create_issue).with(CoreTap.instance.full_name, anything, "https://example.com/gist")
        command.run
      end
    end

    test_each(%w[--build-from-source --build-bottle --cc=clang --HEAD]) do |flag|
      it "routes a recorded #{flag} build to Discussions" do
        ENV["HOMEBREW_DEVELOPER"] = "1"
        failed_formula.logs.mkpath
        (failed_formula.logs/"00.options.out").write("testball #{flag}")
        expect { command.run }.to raise_error(SystemExit)
          .and output(/Please do not file Homebrew issues for problems specific to Tier 3/).to_stderr
      end
    end
  end

  describe ".truncate_text_to_approximate_size" do
    let(:glue) { "\n[...snip...]\n" } # hard-coded copy from truncate_text_to_approximate_size

    it "truncates long text to approximate size" do
      n = 20
      long_s = "x" * 40

      s = described_class.truncate_text_to_approximate_size(long_s, n)
      expect([s.length, s]).to match([eq(n), match(/^x+#{Regexp.escape(glue)}x+$/)])
    end

    it "respects front_weight: 0.0" do
      n = 20
      long_s = "x" * 40

      s = described_class.truncate_text_to_approximate_size(long_s, n, front_weight: 0.0)
      expect(s).to eq(glue + ("x" * (n - glue.length)))
    end

    it "respects front_weight: 1.0" do
      n = 20
      long_s = "x" * 40

      s = described_class.truncate_text_to_approximate_size(long_s, n, front_weight: 1.0)
      expect(s).to eq(("x" * (n - glue.length)) + glue)
    end
  end
end
