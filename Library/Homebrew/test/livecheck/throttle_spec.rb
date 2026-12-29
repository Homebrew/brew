# typed: true
# frozen_string_literal: true

require "livecheck/livecheck"

RSpec.describe Homebrew::Livecheck do
  describe ".throttled_version" do
    let(:package) do
      formula(url: "https://example.com/package-0.0.1.tar.gz")
    end

    it "selects the highest version allowed by the release interval" do
      matches = %w[0.0.3 0.0.4 0.0.5].to_h { |version| [version, Version.new(version)] }

      expect(described_class.throttled_version(package, matches, Version.new("0.0.5"), throttle_rate: 4))
        .to eq(Version.new("0.0.4"))
    end

    it "returns no version while the time interval has not elapsed" do
      allow(described_class).to receive(:throttle_interval_elapsed?).and_return(false)

      expect(described_class.throttled_version(package, {}, Version.new("0.0.5"), throttle_days: 1)).to be_nil
    end

    it "allows the latest version once the time interval has elapsed" do
      allow(described_class).to receive(:throttle_interval_elapsed?).and_return(true)

      expect(described_class.throttled_version(package, {}, Version.new("0.0.5"), throttle_days: 1))
        .to eq(Version.new("0.0.5"))
    end
  end

  describe ".formula_or_cask_last_updated_timestamp" do
    let(:package) { formula(url: "https://example.com/package-0.0.1.tar.gz") }
    let(:tap) { instance_double(Tap, git?: true, path: Pathname("/tmp/homebrew-core")) }
    let(:formula_versions) { instance_double(FormulaVersions) }

    def formula_file = "Formula/package.rb"

    def stub_git(*args, output:, **options)
      allow(Utils).to receive(:popen_read).with(Utils::Git.git, *args, chdir: tap.path, **options).and_return(output)
    end

    def stub_revisions(revisions)
      allow(formula_versions).to receive(:rev_list).with("HEAD") do |&block|
        revisions.each_key { |revision| block.call(revision, formula_file) }
      end
      revisions.each do |revision, version|
        stable = instance_double(SoftwareSpec, version: Version.new(version))
        allow(formula_versions).to receive(:formula_at_revision).with(revision, formula_file)
                                                                .and_yield(instance_double(Formula, stable:))
      end
    end

    def stub_unloadable_revision(revision, error)
      allow(formula_versions).to receive(:formula_at_revision).with(revision, formula_file).and_raise(error)
    end

    before do
      allow(package).to receive_messages(tap:, path: tap.path/formula_file)
      allow(Utils::Git).to receive(:available?).and_return(true)
      allow(FormulaVersions).to receive(:new).with(package).and_return(formula_versions)
      stub_git("rev-parse", "origin/HEAD", output: "")
      stub_git("show", "-s", "--format=%ct", "ccc333", output: "1711731600\n")
    end

    it "uses the last version update found before a revision that cannot be loaded" do
      stub_revisions("ccc333" => "0.0.1", "bbb222" => "0.0.1")
      stub_unloadable_revision("bbb222", MacOSVersion::Error.new("unknown"))

      expect(described_class.formula_or_cask_last_updated_timestamp(package)).to eq(1711731600)
    end

    it "compares against the formula's own version when `origin/HEAD` cannot be loaded" do
      stub_git("rev-parse", "origin/HEAD", output: "ddd444\n")
      stub_unloadable_revision("ddd444", LegacyDSLError.new(:sha1, "deadbeef"))
      stub_revisions("ccc333" => "0.0.1", "aaa111" => "0.0.0")

      expect(described_class.formula_or_cask_last_updated_timestamp(package)).to eq(1711731600)
    end

    it "falls back to the latest commit of a formula without a version update" do
      stub_revisions({})
      stub_git("symbolic-ref", "refs/remotes/origin/HEAD", "--short", output: "", err: :close)
      %w[origin/HEAD origin/main main].each do |ref|
        stub_git("log", ref, "-1", "--format=%ct", "--", formula_file, output: "", err: :close)
      end
      stub_git("log", "HEAD", "-1", "--format=%ct", "--", formula_file, output: "1700000000\n", err: :close)

      expect(described_class.formula_or_cask_last_updated_timestamp(package)).to eq(1700000000)
    end

    it "falls back to the latest commit when the version update's timestamp is not valid UTF-8" do
      stub_revisions("ccc333" => "0.0.1")
      stub_git("show", "-s", "--format=%ct", "ccc333", output: "\xFF\n")
      stub_git("symbolic-ref", "refs/remotes/origin/HEAD", "--short", output: "origin/main\n", err: :close)
      stub_git("log", "origin/main", "-1", "--format=%ct", "--", formula_file, output: "1700000000\n", err: :close)

      expect(described_class.formula_or_cask_last_updated_timestamp(package)).to eq(1700000000)
    end

    it "returns nil for a cask whose source file cannot be made relative to the tap" do
      cask = Cask::Cask.new("test")
      allow(cask).to receive_messages(tap:, sourcefile_path: Pathname("Casks/test.rb"))
      stub_git("symbolic-ref", "refs/remotes/origin/HEAD", "--short", output: "", err: :close)

      expect(described_class.formula_or_cask_last_updated_timestamp(cask)).to be_nil
    end
  end
end
