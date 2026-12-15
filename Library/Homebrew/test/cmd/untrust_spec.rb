# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "cmd/untrust"
require "trust"

RSpec.describe Homebrew::Cmd::Untrust, :trust_store do
  it_behaves_like "parseable arguments"

  context "with a trusted tap" do
    sig { returns(Pathname) }
    let(:trust_home) { Pathname(TEST_TMPDIR)/"untrust-tap" }

    before do
      trust_home.mkpath
      (trust_home/"trust.json").write(<<~JSON)
        {
          "trustedtaps": [
            "thirdparty/foo"
          ]
        }
      JSON
    end

    after { FileUtils.rm_rf trust_home if trust_home }

    it "removes the tap's trust entry", :aggregate_failures, :integration_test do
      expect { brew "untrust", "thirdparty/foo", "HOMEBREW_USER_CONFIG_HOME" => trust_home.to_s }
        .to output(%r{Untrusted tap: thirdparty/foo}).to_stdout.and be_a_success

      expect(trust_home/"trust.json").not_to exist
    end
  end

  it "notes official taps are always trusted" do
    expect { described_class.new(["homebrew/core"]).run }
      .to output("Official tap homebrew/core is always trusted.\n").to_stdout
  end

  it "untrusts a command with the plural switch alias", :aggregate_failures do
    expect(Homebrew::Trust).to receive(:untrust!).with(:command, "thirdparty/foo/hello").and_return(true)

    expect { described_class.new(["--commands", "thirdparty/foo/hello"]).run }
      .to output("Untrusted command: thirdparty/foo/hello\n").to_stdout
  end

  context "with custom-remote tap items" do
    before do
      tap = Tap.fetch("thirdparty", "custom")
      tap.path.mkpath
      system "git", "-C", tap.path.to_s, "init"
      system "git", "-C", tap.path.to_s, "remote", "add", "origin", "https://gitlab.com/other/repo"
      Homebrew::Trust.trust!(:formula, "thirdparty/custom/bar")
      Homebrew::Trust.trust!(:formula, "https://gitlab.com/other/repo/bar")
    end

    after do
      Homebrew::Trust.clear!(:formula)
      FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"thirdparty"
    end

    it "untrusts legacy and remote-qualified entries", :aggregate_failures do
      expect { described_class.new(["--formula", "thirdparty/custom/bar"]).run }
        .to output("Untrusted formula: thirdparty/custom/bar\n").to_stdout
      expect(Homebrew::Trust.trusted_entries(:formula)).to be_empty
      expect(Homebrew::Trust.trusted?(:formula, "thirdparty/custom/bar")).to be(false)
    end
  end

  context "with a custom remote whose case differs" do
    before do
      tap = Tap.fetch("thirdparty", "custom")
      tap.path.mkpath
      system "git", "-C", tap.path.to_s, "init"
      system "git", "-C", tap.path.to_s, "remote", "add", "origin", "https://GitLab.com/Other/Repo"
      Homebrew::Trust.trust!(*Homebrew::Trust.target("thirdparty/custom/bar", type: :formula))
    end

    after do
      Homebrew::Trust.clear!(:formula)
      FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"thirdparty"
    end

    it "untrusts the stored items", :aggregate_failures do
      expect { described_class.new(["thirdparty/custom"]).run }
        .to output("Untrusted tap: https://gitlab.com/other/repo\n").to_stdout
      expect(Homebrew::Trust.trusted?(:formula, "thirdparty/custom/bar")).to be(false)
    end
  end

  context "with individually trusted items" do
    before do
      allow(Homebrew::Trust).to receive(:trusted_entries).with(:formula).and_return(["thirdparty/foo/bar"])
      allow(Homebrew::Trust).to receive(:trusted_entries).with(:cask).and_return(["thirdparty/foo/baz"])
      allow(Homebrew::Trust).to receive(:trusted_entries).with(:command).and_return(["thirdparty/foo/hello"])
    end

    it "untrusts all items from the tap", :aggregate_failures do
      expect(Homebrew::Trust).to receive(:untrust!).with(:tap, "thirdparty/foo").and_return(false)
      expect(Homebrew::Trust).to receive(:untrust!).with(:formula, "thirdparty/foo/bar").and_return(true)
      expect(Homebrew::Trust).to receive(:untrust!).with(:cask, "thirdparty/foo/baz").and_return(true)
      expect(Homebrew::Trust).to receive(:untrust!).with(:command, "thirdparty/foo/hello").and_return(true)
      expect { described_class.new(["thirdparty/foo"]).run }.to output("Untrusted tap: thirdparty/foo\n").to_stdout
    end
  end

  context "with no arguments" do
    before do
      tap = Tap.fetch("untrustlist", "foo")
      tap.cask_dir.mkpath
      (tap.cask_dir/"bar.rb").write("cask 'bar'\n")
    end

    after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"untrustlist" }

    it "lists untrusted entries" do
      expect { described_class.new([]).run }
        .to output(<<~EOS).to_stdout
          Untrusted taps:
            untrustlist/foo
          Untrusted casks:
            untrustlist/foo/bar
        EOS
    end
  end
end
