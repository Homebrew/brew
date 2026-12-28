# typed: true
# frozen_string_literal: true

require "download_strategy"

RSpec.describe VCSDownloadStrategy do
  let(:url) { "https://example.com/bar" }
  let(:bazaar_strategy) { BazaarDownloadStrategy.new(url, "baz", nil) }
  let(:cvs_strategy) { CVSDownloadStrategy.new(url, "baz", nil) }

  describe "#cached_location" do
    it "returns the path of the cached resource" do
      allow_any_instance_of(described_class).to receive(:cache_tag).and_return("foo")
      downloader = Class.new(described_class).new(url, "baz", nil)
      expect(downloader.cached_location).to eq(HOMEBREW_CACHE/"baz--foo")
    end
  end

  describe "ref keywords" do
    let(:strategy) { MercurialDownloadStrategy.new(url, "baz", nil, **refs) }

    test_each_hash({
      { tag: "v1" }                       => ["--rev", "v1"],
      { branch: "main" }                  => ["--branch", "main"],
      { revision: "abc" }                 => ["--rev", "abc"],
      { tag: "v1", branch: "main" }       => ["--rev", "v1"],
      { branch: "main", revision: "abc" } => ["--branch", "main"],
      { tag: nil, branch: "main" }        => ["--branch", "main"],
      {}                                  => [],
    }) do |ref_specs, flags|
      context "with #{ref_specs.inspect}" do
        let(:refs) { ref_specs }

        it "clones with #{flags.inspect}" do
          expect(strategy).to receive(:command!)
            .with("hg", args: ["clone", *flags, url, strategy.cached_location.to_s], timeout: nil)

          strategy.fetch
        end
      end
    end
  end

  describe "#fetch" do
    let(:strategy) { MercurialDownloadStrategy.new(url, "baz", nil, tag: "v1", revision: "abc") }

    before { allow(strategy).to receive(:clone_repo) }

    it "rejects a tag that points at another revision" do
      allow(strategy).to receive(:current_revision).and_return("def")

      expect { strategy.fetch }.to raise_error(RuntimeError, /v1 tag should be abc\nbut is actually def/)
    end

    it "accepts a tag that points at the given revision" do
      allow(strategy).to receive(:current_revision).and_return("abc")

      expect { strategy.fetch }.not_to raise_error
    end
  end

  it "lets Bazaar use the sandbox's private home" do
    allow(Sandbox).to receive(:isolate_operation?).and_return(true)

    expect(bazaar_strategy).to receive(:system_command)
      .with("bzr", hash_including(env: hash_excluding("BZR_HOME")))
      .and_return(instance_double(SystemCommand::Result, stdout: "1\n"))

    bazaar_strategy.last_commit
  end

  it "grants CVS pserver access only to its password file" do
    strategy = CVSDownloadStrategy.new("cvs://:pserver:anonymous@example.com/repo", "baz", nil)
    allow(Sandbox).to receive(:isolate_operation?).and_return(true)
    allow(strategy).to receive(:fetching?).and_return(true)
    ENV["CVS_PASSFILE"] = (mktmpdir/"passwords").to_s

    expect(strategy.command_sandbox&.profile&.rules)
      .to include(have_attributes(allow: true, operation: "file-write*",
                                  filter: have_attributes(path: ENV.fetch("CVS_PASSFILE"), type: :literal)))
  end

  def expect_cvs_password_file(path)
    expect(cvs_strategy).to receive(:system_command!)
      .with("cvs", hash_including(env: hash_including("CVS_PASSFILE" => path)))
      .and_return(instance_double(SystemCommand::Result))

    cvs_strategy.fetch
  end

  it "uses the CVS password file without requiring USER" do
    ENV.delete("USER")
    ENV["CVS_PASSFILE"] = (mktmpdir/"passwords").to_s

    expect_cvs_password_file(ENV.fetch("CVS_PASSFILE"))
  end

  it "finds the default CVS password file in the caller's HOME without USER" do
    home = mktmpdir
    ENV["HOME"] = home.to_s
    ENV.delete("USER")
    ENV.delete("CVS_PASSFILE")

    expect_cvs_password_file("#{home}/.cvspass")
  end

  it "finds the default CVS password file without a passwd entry" do
    home = mktmpdir
    ENV["HOME"] = home.to_s
    ENV.delete("CVS_PASSFILE")
    allow(Etc).to receive(:getpwuid).with(Process.uid).and_raise(ArgumentError)

    expect_cvs_password_file("#{home}/.cvspass")
  end
end
