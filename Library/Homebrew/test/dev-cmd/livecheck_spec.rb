# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/livecheck"

RSpec.describe Homebrew::DevCmd::LivecheckCmd do
  it_behaves_like "parseable arguments"

  it "skips a Formula and Cask with disabled livechecks", :cask, :integration_test do
    content = <<~RUBY
      desc "Some test"
      homepage "https://github.com/Homebrew/brew"
      url "https://brew.sh/test-1.0.0.tgz"

      livecheck do
        skip "integration test"
      end
    RUBY
    setup_test_formula("test", content)

    # Skip the autobump list check, which downloads the formula and cask APIs.
    expect { brew "livecheck", "--autobump", "test", "latest-with-livecheck-skip" }
      .to output(/latest-with-livecheck-skip: skipped.*test: skipped - integration test/m).to_stdout
      .and not_to_output.to_stderr.and be_a_success
  end

  context "with an autobumped formula" do
    before do
      allow(Utils::GemSetup).to receive(:install_bundler_gems!)
      allow(CoreTap.instance).to receive(:autobump).and_return(["autobumped"])
    end

    it "only checks the other formula" do
      autobumped, other = %w[autobumped other].map { formula(it, tap: CoreTap.instance, url: "foo-1.0") }
      cmd = described_class.new(["autobumped", "other"])
      allow(cmd.args.named).to receive(:to_formulae_and_casks_with_taps).and_return([autobumped, other])
      expect(Homebrew::Livecheck).to receive(:run_checks).with([other], any_args)
      cmd.run
    end
  end

  it "gives an error when no arguments are given and there's no watchlist" do
    allow(Utils::GemSetup).to receive(:install_bundler_gems!)

    with_env("HOMEBREW_LIVECHECK_WATCHLIST" => ".this_should_not_exist") do
      expect { described_class.new([]).run }
        .to raise_error(UsageError, /No formulae or casks to check/)
    end
  end

  context "with an empty watchlist" do
    before do
      allow(Utils::GemSetup).to receive(:install_bundler_gems!)
      dir = mktmpdir
      watchlist = dir/"livecheck_watchlist.txt"
      watchlist.write("# empty\n")
      ENV["HOMEBREW_LIVECHECK_WATCHLIST"] = watchlist.to_s
    end

    it "uses the watchlist before all trusted packages", :aggregate_failures do
      expect(Formula).not_to receive(:all)
      expect(Cask::Cask).not_to receive(:all)
      expect { described_class.new([]).run }.to raise_error(UsageError, /No formulae or casks to check/)
    end

    it "prints its arguments and the watchlist's path when debugging verbosely" do
      expect { described_class.new(["--debug", "--verbose"]).run }
        .to raise_error(UsageError, /No formulae or casks to check/)
        .and output(/\A.*Args.*\n#{Regexp.escape(ENV.fetch("HOMEBREW_LIVECHECK_WATCHLIST"))}\n\z/).to_stdout
    end
  end

  context "when selecting the packages to check" do
    before { allow(Utils::GemSetup).to receive(:install_bundler_gems!) }

    it "checks the formulae and casks of the tap given with `--tap`" do
      tap = Tap.fetch("homebrew/foo")
      write_test_file(tap.path/"Formula/tapped-formula.rb", <<~RUBY)
        class TappedFormula < Formula
          url "https://brew.sh/tapped-formula-1.0.tgz"
        end
      RUBY
      write_test_file(tap.path/"Casks/tapped-cask.rb", <<~RUBY)
        cask "tapped-cask" do
          version "1.0"
          url "https://brew.sh/tapped-cask-1.0.zip"
        end
      RUBY
      expect(Homebrew::Livecheck).to receive(:run_checks).with(
        [an_object_having_attributes(full_name: "homebrew/foo/tapped-cask"),
         an_object_having_attributes(full_name: "homebrew/foo/tapped-formula")], any_args
      )

      described_class.new(["--tap=homebrew/foo", "--autobump"]).run
    end

    it "checks the installed formulae and casks with `--installed`" do
      installed_formula = formula("installed-formula", url: "https://brew.sh/installed-formula-1.0.tgz")
      installed_cask = Cask::Cask.new("installed-cask")
      allow(Formula).to receive(:installed).and_return([installed_formula])
      allow(Cask::Caskroom).to receive(:casks).and_return([installed_cask])
      expect(Homebrew::Livecheck).to receive(:run_checks).with([installed_cask, installed_formula], any_args)

      described_class.new(["--installed", "--autobump"]).run
    end
  end

  context "when the watchlist disappears before it is read" do
    before do
      allow(Utils::GemSetup).to receive(:install_bundler_gems!)
      watchlist = "#{mktmpdir}/livecheck_watchlist.txt"
      ENV["HOMEBREW_LIVECHECK_WATCHLIST"] = watchlist
      allow(File).to receive(:exist?).and_call_original
      allow(File).to receive(:exist?).with(watchlist).and_return(true)
    end

    it "exits with an error" do
      expect { described_class.new([]).run }
        .to output(/No such file or directory/).to_stderr.and raise_error(SystemExit)
    end
  end
end
