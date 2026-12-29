# typed: true
# frozen_string_literal: true

require "bundle"
require "bundle/skipper"
require "bundle/tap"

RSpec.describe Homebrew::Bundle::Tap do
  # `taps` memoises the stubbed `Tap` doubles, which must not outlive the example.
  after do
    described_class.reset!
  end

  describe "dumping" do
    subject(:dumper) { described_class }

    context "when there is no tap" do
      before do
        described_class.reset!
        allow(Tap).to receive(:select).and_return []
      end

      specify do
        expect(dumper).to have_attributes(tap_names: be_empty, dump: eql(""))
      end
    end

    shared_context "with taps" do
      before do
        described_class.reset!

        bar = instance_double(Tap, name: "bitbucket/bar", custom_remote?: true,
                              remote: "https://bitbucket.org/bitbucket/bar.git",
                              default_remote: "https://github.com/bitbucket/homebrew-bar")
        baz = instance_double(Tap, name: "homebrew/baz", custom_remote?: false, remote: nil)
        foo = instance_double(Tap, name: "homebrew/foo", custom_remote?: false, remote: nil)

        ENV["HOMEBREW_GITHUB_API_TOKEN_BEFORE"] = ENV.fetch("HOMEBREW_GITHUB_API_TOKEN", nil)
        ENV["HOMEBREW_GITHUB_API_TOKEN"] = "some-token"
        private_tap = instance_double(Tap, name: "privatebrew/private", custom_remote?: true,
          remote: "https://#{ENV.fetch("HOMEBREW_GITHUB_API_TOKEN")}@github.com/privatebrew/homebrew-private",
          default_remote: "https://github.com/privatebrew/homebrew-private")

        [bar, baz, foo, private_tap].each do |tap|
          allow(tap).to receive(:matches_reference?) { |reference| reference == tap.remote }
        end

        allow(Tap).to receive(:select).and_return [bar, baz, foo, private_tap]
      end

      after do
        ENV["HOMEBREW_GITHUB_API_TOKEN"] = ENV.fetch("HOMEBREW_GITHUB_API_TOKEN_BEFORE", nil)
        ENV.delete("HOMEBREW_GITHUB_API_TOKEN_BEFORE")
      end
    end

    context "with taps" do
      include_context "with taps"

      it "returns list of information" do
        expect(dumper.tap_names).not_to be_empty
      end

      it "dumps output" do
        expected_output = <<~RUBY
          tap "bitbucket/bar", "https://bitbucket.org/bitbucket/bar.git"
          tap "homebrew/baz"
          tap "homebrew/foo"
          tap "privatebrew/private", "https://\#{ENV.fetch("HOMEBREW_GITHUB_API_TOKEN")}@github.com/privatebrew/homebrew-private"
        RUBY
        expect(dumper.dump).to eql(expected_output.chomp)
      end

      it "dumps the taps whatever the dump options are" do
        expect(dumper.dump_output(describe: true, no_restart: true))
          .to start_with(%Q(tap "bitbucket/bar", "https://bitbucket.org/bitbucket/bar.git"\ntap "homebrew/baz"\n))
      end
    end

    context "with taps and trusted true" do
      include_context "with taps"

      before do
        allow(Homebrew::Trust).to receive(:trusted_entries).and_return([])
        allow(Homebrew::Trust).to receive(:trusted_entries).with(:tap)
                                                           .and_return(["https://bitbucket.org/bitbucket/bar.git"])
      end

      it "dumps trusted taps" do
        expect(dumper.dump).to include(
          "tap \"bitbucket/bar\", \"https://bitbucket.org/bitbucket/bar.git\", trusted: true",
        )
      end
    end

    context "with taps and a default GitHub repository" do
      include_context "with taps"

      before do
        described_class.reset!
        tap = instance_double(Tap, name: "alternatert/tap", custom_remote?: false,
          remote: "git@github.com:AlternateRT/homebrew-tap.git",
          default_remote: "https://github.com/alternatert/homebrew-tap")

        allow(tap).to receive(:matches_reference?) { |reference| reference == tap.remote }
        allow(Tap).to receive(:select).and_return [tap]
      end

      it "dumps the clone target" do
        expect(dumper.dump).to eql(
          "tap \"alternatert/tap\", \"git@github.com:AlternateRT/homebrew-tap.git\"",
        )
      end
    end

    context "with taps and trusted hash values" do
      include_context "with taps"

      before do
        allow(Homebrew::Trust).to receive(:trusted_entries).with(:tap).and_return([])
        allow(Homebrew::Trust).to receive(:trusted_entries).with(:formula)
                                                           .and_return(["https://bitbucket.org/bitbucket/bar.git/foo"])
        allow(Homebrew::Trust).to receive(:trusted_entries).with(:cask)
                                                           .and_return(["https://bitbucket.org/bitbucket/bar.git/baz"])
        allow(Homebrew::Trust).to receive(:trusted_entries).with(:command)
                                                           .and_return(["https://bitbucket.org/bitbucket/bar.git/qux"])
      end

      it "dumps partially trusted tap entries" do
        expect(dumper.dump).to include(
          "tap \"bitbucket/bar\", \"https://bitbucket.org/bitbucket/bar.git\", " \
          "trusted: { formulae: [\"foo\"], casks: [\"baz\"], commands: [\"qux\"] }",
        )
      end
    end
  end

  describe "installing" do
    describe ".installed_taps" do
      before do
        described_class.reset!
      end

      it "calls Homebrew" do
        expect { described_class.installed_taps }.not_to raise_error
      end
    end

    context "when tap is installed" do
      before do
        allow(described_class).to receive(:installed_taps).and_return(["homebrew/cask"])
      end

      it "skips", :aggregate_failures do
        expect(Homebrew::Bundle).not_to receive(:system)
        expect(described_class.preinstall!("homebrew/cask")).to be(false)
      end

      it "is up to date only for an installed tap", :aggregate_failures do
        expect(described_class.new.installed_and_up_to_date?("homebrew/cask")).to be(true)
        expect(described_class.new.installed_and_up_to_date?("homebrew/foo")).to be(false)
      end
    end

    it "does not support batch installation", :aggregate_failures do
      expect(described_class.batch_installable?("homebrew/cask")).to be(false)
      expect { described_class.install_batch!([]) }.to raise_error(NotImplementedError)
    end

    context "with a new tap using the repository root" do
      let(:root_tap) { Tap.fetch("bundle-test/rootformula") }
      let(:tap_command) do
        receive(:system).with(HOMEBREW_BREW_FILE, "tap", root_tap.name, verbose: false) do
          write_test_file(root_tap.path/"foo.rb", "")
          true
        end
      end

      before do
        allow(described_class).to receive(:installed_taps).and_return([])
        FileUtils.rm_rf(root_tap.path)
        root_tap.clear_cache
      end

      after do
        FileUtils.rm_rf(root_tap.path)
        Utils::Path.rmdir_if_possible(root_tap.path.parent)
      end

      it "clears cached tap contents after tapping", :aggregate_failures do
        expect(root_tap.formula_dir).to eq(root_tap.path/"Formula")
        expect(Homebrew::Bundle).to tap_command
        expect(described_class.install!(root_tap.name)).to be(true)
        expect(root_tap.formula_dir).to eq(root_tap.path)
        expect(root_tap.formula_files_by_name).to include("foo" => root_tap.path/"foo.rb")
      end
    end

    context "when tap is not installed" do
      before do
        allow(described_class).to receive(:installed_taps).and_return([])
      end

      it "taps", :aggregate_failures do
        expect(Homebrew::Bundle).to receive(:system).with(HOMEBREW_BREW_FILE, "tap", "homebrew/cask",
                                                          verbose: false).and_return(true)
        expect(described_class.preinstall!("homebrew/cask")).to be(true)
        expect(described_class.install!("homebrew/cask")).to be(true)
      end

      it "taps with clone target", :aggregate_failures do
        expect(Homebrew::Bundle).to \
          receive(:system).with(HOMEBREW_BREW_FILE, "tap", "homebrew/cask", "clone_target_path",
                                verbose: false).and_return(true)
        expect(described_class.preinstall!("homebrew/cask", clone_target: "clone_target_path")).to be(true)
        expect(described_class.install!("homebrew/cask", clone_target: "clone_target_path")).to be(true)
      end

      it "fails with clone target", :aggregate_failures do
        expect(Homebrew::Bundle).to \
          receive(:system).with(HOMEBREW_BREW_FILE, "tap", "homebrew/cask", "clone_target_path",
                                verbose: false).and_return(false)
        expect(described_class.preinstall!("homebrew/cask", clone_target: "clone_target_path")).to be(true)
        expect(described_class.install!("homebrew/cask", clone_target: "clone_target_path")).to be(false)
      end
    end
  end
end
