# typed: true
# frozen_string_literal: true

require "vulns/scanner"

RSpec.describe Homebrew::Vulns::Scanner do
  describe ".resolved_ids" do
    it "collects security-type resolves across all patches, deduplicated with their casing kept" do
      patches = [
        { "url"      => "https://deb.debian.org/foo.debian.tar.xz",
          "resolves" => [{ "type" => "security", "id" => "CVE-2016-2399" },
                         { "type" => "security", "id" => "CVE-2017-9122" }] },
        { "url"      => "https://example.com/extra.diff",
          "resolves" => [{ "type" => "security", "id" => "GHSA-xr7r-f8xq-vfvv" },
                         { "type" => "security", "id" => "CVE-2017-9122" }] },
      ]
      expect(described_class.resolved_ids(patches))
        .to eq ["CVE-2016-2399", "CVE-2017-9122", "GHSA-xr7r-f8xq-vfvv"]
    end

    it "ignores defect-type resolves" do
      patches = [
        { "resolves" => [{ "type" => "defect", "id" => "https://bugs.example.com/1234" },
                         { "type" => "security", "id" => "CVE-2024-0001" }] },
      ]
      expect(described_class.resolved_ids(patches)).to eq ["CVE-2024-0001"]
    end

    it "returns empty for no patches" do
      expect(described_class.resolved_ids([])).to eq []
    end

    it "handles patches without a resolves key" do
      expect(described_class.resolved_ids([{ "url" => "https://example.com/x.diff" }])).to eq []
    end
  end

  describe ".source_from_sbom" do
    it "returns the -src package downloadLocation and versionInfo" do
      prefix = TEST_FIXTURE_DIR/"vulns"
      expect(described_class.source_from_sbom(prefix))
        .to eq ["https://github.com/nektos/act/archive/refs/tags/v0.2.80.tar.gz", "0.2.80"]
    end

    it "returns nil when no SBOM file exists" do
      expect(described_class.source_from_sbom(Pathname("/nonexistent"))).to be_nil
    end

    it "returns the versionInfo when downloadLocation is NOASSERTION" do
      Dir.mktmpdir do |dir|
        prefix = Pathname(dir)
        (prefix/"sbom.spdx.json").write JSON.generate(
          packages: [{ SPDXID: "SPDXRef-Archive-x-src", downloadLocation: "NOASSERTION", versionInfo: "1.2.3" }],
        )
        expect(described_class.source_from_sbom(prefix)).to eq [nil, "1.2.3"]
      end
    end

    it "returns nil when both downloadLocation and versionInfo are NOASSERTION" do
      Dir.mktmpdir do |dir|
        prefix = Pathname(dir)
        (prefix/"sbom.spdx.json").write JSON.generate(
          packages: [{ SPDXID:           "SPDXRef-Archive-x-src",
                       downloadLocation: "NOASSERTION",
                       versionInfo:      "NOASSERTION" }],
        )
        expect(described_class.source_from_sbom(prefix)).to be_nil
      end
    end

    it "returns nil when the SBOM is unparseable" do
      Dir.mktmpdir do |dir|
        prefix = Pathname(dir)
        (prefix/"sbom.spdx.json").write "not json"
        expect(described_class.source_from_sbom(prefix)).to be_nil
      end
    end
  end

  describe "#build_target" do
    context "for a non-forge tarball" do
      let(:target) do
        curl = formula("curl") do
          T.bind(self, T.class_of(Formula))
          url "https://curl.se/download/curl-8.5.0.tar.bz2"
          head "https://github.com/curl/curl.git"
        end

        described_class.new([curl]).build_target(curl)
      end

      it "derives repo from head and tag from stable version" do
        expect(target).to have_attributes(repo_url: "https://github.com/curl/curl", tag: "8.5.0", version: "8.5.0")
      end
    end

    context "when no candidate is a supported forge" do
      let(:target) do
        bash = formula("bash") do
          T.bind(self, T.class_of(Formula))
          homepage "https://www.gnu.org/software/bash/"
          url "https://ftpmirror.gnu.org/gnu/bash/bash-5.3.tar.gz"
          head "https://git.savannah.gnu.org/git/bash.git"
        end

        described_class.new([bash]).build_target(bash)
      end

      it "queries a non-forge head URL verbatim" do
        expect(target).to have_attributes(repo_url: "https://git.savannah.gnu.org/git/bash.git", tag: "5.3")
      end
    end

    it "queries a non-forge stable URL verbatim when its path yields a tag" do
      thing = formula("thing", url: "https://gitea.example.com/owner/thing/archive/v1.2.3.tar.gz")

      target = described_class.new([thing]).build_target(thing)

      expect(target).to have_attributes(repo_url: "https://gitea.example.com/owner/thing/archive/v1.2.3.tar.gz",
                                        tag:      "v1.2.3")
    end

    context "with an explicit stable tag" do
      let(:target) do
        aom = formula("aom") do
          T.bind(self, T.class_of(Formula))
          homepage "https://github.com/AomediaOrg/aom"
          url "https://aomedia.googlesource.com/aom.git", tag: "v3.13.1"
        end

        described_class.new([aom]).build_target(aom)
      end

      it "prefers the tag over the derived version" do
        expect(target).to have_attributes(repo_url: "https://github.com/aomediaorg/aom", tag: "v3.13.1")
      end
    end

    context "when the SBOM downloadLocation has no extractable tag" do
      let!(:curl) do
        formula("curl") do
          T.bind(self, T.class_of(Formula))
          url "https://curl.se/download/curl-8.5.0.tar.bz2"
          head "https://github.com/curl/curl.git"
        end
      end

      before do
        dir = mktmpdir.to_s
        prefix = Pathname(dir)
        (prefix/"sbom.spdx.json").write JSON.generate(
          packages: [{ SPDXID:           "SPDXRef-Archive-curl-src",
                       downloadLocation: "https://curl.se/download/curl-8.4.0.tar.bz2",
                       versionInfo:      "8.4.0" }],
        )
        allow(curl)
          .to receive_messages(any_installed_prefix: prefix, any_installed_version: PkgVersion.parse("8.4.0"))
      end

      it "queries the SBOM versionInfo" do
        target = described_class.new([curl]).build_target(curl)

        expect(target)
          .to have_attributes(repo_url: "https://github.com/curl/curl", tag: "8.4.0", from_installed_sbom: true)
      end
    end

    context "when the SBOM downloadLocation host is unsupported" do
      let!(:bash) do
        formula("bash") do
          T.bind(self, T.class_of(Formula))
          homepage "https://www.gnu.org/software/bash/"
          url "https://ftpmirror.gnu.org/gnu/bash/bash-5.3.tar.gz"
          head "https://git.savannah.gnu.org/git/bash.git"
        end
      end

      before do
        dir = mktmpdir.to_s
        prefix = Pathname(dir)
        (prefix/"sbom.spdx.json").write JSON.generate(
          packages: [{ SPDXID:           "SPDXRef-Archive-bash-src",
                       downloadLocation: "https://ftpmirror.gnu.org/gnu/bash/bash-5.2.tar.gz",
                       versionInfo:      "5.2" }],
        )
        allow(bash).to receive_messages(any_installed_prefix: prefix, any_installed_version: PkgVersion.parse("5.2"))
      end

      it "queries a non-forge head URL verbatim" do
        target = described_class.new([bash]).build_target(bash)

        expect(target).to have_attributes(repo_url:            "https://git.savannah.gnu.org/git/bash.git",
                                          tag:                 "5.2",
                                          from_installed_sbom: true)
      end
    end
  end

  describe "#scan" do
    subject(:act) do
      formula("act", url: "https://github.com/nektos/act/archive/refs/tags/v0.2.84.tar.gz")
    end

    let(:libquicktime) do
      formula("libquicktime") do
        T.bind(self, T.class_of(Formula))
        url "https://github.com/owner/libquicktime/archive/refs/tags/v1.2.4.tar.gz"
        patch do
          url "https://deb.debian.org/debian/pool/main/libq/libquicktime/libquicktime_1.2.4-12.debian.tar.xz"
          sha256 "abc"
          resolves "CVE-2016-2399", "CVE-2017-9122"
        end
      end
    end

    let(:installed_prefix) { TEST_FIXTURE_DIR/"vulns" }

    def openssl
      formula("openssl@3") do
        T.bind(self, T.class_of(Formula))
        url "https://github.com/openssl/openssl/releases/download/openssl-3.0.0/openssl-3.0.0.tar.gz"
      end
    end

    def unsupported
      formula("aom") do
        T.bind(self, T.class_of(Formula))
        url "https://aomedia.googlesource.com/aom.git", tag: "v3.13.1"
      end
    end

    def osv_record(id, severity: "HIGH", **extra)
      { "id" => id, "database_specific" => { "severity" => severity } }.merge(extra)
    end

    before do
      allow(Homebrew::Vulns::OSV).to receive(:vulnerability) { |id| osv_record(id) }
    end

    context "with an open advisory for one of two formulae" do
      before { allow(Homebrew::Vulns::OSV).to receive(:query_batch).and_return([[{ "id" => "CVE-2024-1111" }], []]) }

      let(:results) { described_class.new([act, openssl]).scan }

      it "returns findings for formulae with open vulnerabilities", :aggregate_failures do
        expect(results).to have_attributes(checked: 2, skipped: 0, any_open?: true)
        expect(results.findings).to contain_exactly(have_attributes({
          name: "act", version: "0.2.84", tag: "v0.2.84", repo_url: "https://github.com/nektos/act",
          open: [have_attributes(id: "CVE-2024-1111")], patched: []
        }))
      end
    end

    it "reports empty results when nothing is found" do
      allow(Homebrew::Vulns::OSV).to receive(:query_batch).and_return([[], []])
      results = described_class.new([act, openssl]).scan
      expect(results).to have_attributes(any_open?: be(false), findings: [])
    end

    it "skips formulae without a queryable repo URL and tag" do
      allow(Homebrew::Vulns::OSV).to receive(:query_batch).with(
        [{ ecosystem: "GIT", name: "https://github.com/nektos/act", version: "v0.2.84" }],
      ).and_return([[]])

      results = described_class.new([act, unsupported]).scan

      expect([results.checked, results.skipped]).to all(eq(1))
    end

    it "queries nothing when no formula is queryable", :aggregate_failures do
      expect(Homebrew::Vulns::OSV).not_to receive(:query_batch)
      results = described_class.new([unsupported]).scan
      expect(results.checked).to eq 0
      expect(results.skipped).to eq 1
      expect(results.findings).to eq []
    end

    context "with vulnerability IDs" do
      let(:vulnerability_lookup) do
        receive(:vulnerability)
          .with("CVE-2024-1111")
          .and_return(osv_record("CVE-2024-1111", severity: "CRITICAL"))
      end

      before do
        allow(Homebrew::Vulns::OSV).to receive(:query_batch)
          .and_return([[{ "id" => "CVE-2024-1111" }, { "id" => "CVE-2024-2222" }]])
      end

      it "fetches a full record for each ID", :aggregate_failures do
        expect(Homebrew::Vulns::OSV).to vulnerability_lookup
        expect(Homebrew::Vulns::OSV)
          .to receive(:vulnerability).with("CVE-2024-2222").and_return(osv_record("CVE-2024-2222", severity: "LOW"))

        results = described_class.new([act]).scan

        expect(results.findings.fetch(0).open.map(&:id)).to contain_exactly("CVE-2024-1111", "CVE-2024-2222")
      end
    end

    context "with a specific tag" do
      before do
        allow(Homebrew::Vulns::OSV).to receive(:query_batch).and_return([[{ "id" => "CVE-2024-1111" }]])
        allow(Homebrew::Vulns::OSV).to receive(:vulnerability).with("CVE-2024-1111").and_return(
          osv_record("CVE-2024-1111",
                     "affected" => [{ "ranges" => [{ "type"   => "SEMVER",
                                                     "events" => [{ "introduced" => "0" },
                                                                  { "fixed" => "0.2.0" }] }] }]),
        )
      end

      it "drops vulnerabilities that do not affect the queried tag" do
        results = described_class.new([act]).scan

        expect(results.findings).to eq []
      end
    end

    def stub_fix_commits(versions, repository, fix_commits)
      allow(Homebrew::Vulns::OSV).to receive(:vulnerability) do |id|
        osv_record(id, "affected" => [{
          "versions" => versions,
          "ranges"   => [{ "type" => "GIT", "repo" => repository,
                           "events" => [{ "introduced" => "0" }, { "fixed" => fix_commits.fetch(id) }] }],
        }])
      end
    end

    shared_context "with commit-only fixes for an installed release" do
      let(:ffmpeg) do
        formula("ffmpeg") do
          T.bind(self, T.class_of(Formula))
          url "https://ffmpeg.org/releases/ffmpeg-9.2.tar.xz"
          head "https://github.com/FFmpeg/FFmpeg.git"
        end
      end

      let(:versions) { ["n9.1-dev"] }

      let(:fix_commits) { { "CVE-TEST" => fix } }

      def repository = "https://github.com/ffmpeg/ffmpeg"

      def api = "https://api.github.com/repos/ffmpeg/ffmpeg"

      def release = "f" * 40

      def fix = "a" * 40

      def comparison = "#{api}/compare/#{fix}...#{release}?per_page=1"

      before do
        allow(ffmpeg).to receive_messages(any_installed_prefix:  Pathname("/nonexistent"),
                                          any_installed_version: PkgVersion.parse("9.1"))
        allow(described_class).to receive(:source_from_sbom)
          .and_return(["https://ffmpeg.org/ffmpeg-9.1.tar.xz", "9.1"])
        allow(Homebrew::Vulns::OSV).to receive(:query_batch) { [fix_commits.keys.map { |id| { "id" => id } }] }
        allow(Homebrew::Livecheck::Strategy::Git).to receive(:ls_remote_tags)
          .with(repository)
          .and_return(content: "#{release}\trefs/tags/n9.1\n")
        allow(GitHub::API).to receive(:open_rest).with("#{api}/commits/refs%2Ftags%2Fn9.1")
                                                 .and_return("sha" => release)
      end
    end

    context "with commit-only fixes for an installed release" do
      include_context "with commit-only fixes for an installed release"

      before { stub_fix_commits(versions, repository, fix_commits) }

      it "drops a finding only when the release tag contains its fix" do
        expect(%w[ahead identical behind diverged].map do |status|
          allow(GitHub::API).to receive(:open_rest).with(comparison).and_return("status" => status)
          described_class.new([ffmpeg]).scan.any_open?
        end).to eq [false, false, true, true]
      end

      it "keeps findings for installed Git sources unless the source identifies the release" do
        allow(GitHub::API).to receive(:open_rest).with(comparison).and_return("status" => "ahead")
        expect([repository, "#{repository}.git", "#{repository}/archive/refs/tags/n9.1.tar.gz"].map do |url|
          allow(described_class).to receive(:source_from_sbom).and_return([url, "9.1"])
          described_class.new([ffmpeg]).scan.any_open?
        end).to eq [true, true, false]
      end

      it "keeps the finding when the comparison fails" do
        allow(GitHub::API).to receive(:open_rest).with(comparison)
                                                 .and_raise(GitHub::API::HTTPNotFoundError, "Not Found")
        expect(described_class.new([ffmpeg]).scan.any_open?).to be true
      end

      it "keeps the finding when multiple tags match the installed version" do
        allow(Homebrew::Livecheck::Strategy::Git).to receive(:ls_remote_tags).and_return(
          content: "#{release}\trefs/tags/n9.1\n#{fix}\trefs/tags/v9.1\n",
        )
        expect(described_class.new([ffmpeg]).scan.any_open?).to be true
      end

      it "keeps the finding when only the recipe identifies a release" do
        allow(described_class).to receive(:source_from_sbom).and_return(nil)
        expect(Homebrew::Livecheck::Strategy::Git).not_to receive(:ls_remote_tags)
        described_class.new([ffmpeg]).scan
        allow(ffmpeg).to receive(:any_installed_version).and_return(ffmpeg.pkg_version)
        described_class.new([ffmpeg]).scan
      end

      it "keeps a version explicitly listed as affected under either spelling" do
        allow(GitHub::API).to receive(:open_rest).with(comparison).and_return("status" => "ahead")
        expect(%w[n9.1 9.1 v9.1].map do |version|
          versions.replace([version])
          described_class.new([ffmpeg]).scan.any_open?
        end).to all(be true)
      end

      it "keeps a tagged source when OSV explicitly lists the installed version" do
        allow(described_class).to receive(:source_from_sbom)
          .and_return(["#{repository}/archive/refs/tags/n9.1.tar.gz", "9.1"])
        allow(GitHub::API).to receive(:open_rest).with(comparison).and_return("status" => "ahead")
        versions.replace(["9.1"])
        expect(described_class.new([ffmpeg]).scan.any_open?).to be true
      end
    end

    context "with commit-only fixes for an installed release when GitHub reaches its rate limit" do
      include_context "with commit-only fixes for an installed release"

      before do
        stub_fix_commits(versions, repository, fix_commits)
        limited_fix = "b" * 40
        fix_commits.merge!("CVE-LIMITED" => limited_fix, "CVE-UNCHECKED" => "c" * 40)
        allow(GitHub::API).to receive(:credentials).and_return(nil)
        allow(GitHub::API).to receive(:open_rest).with(comparison).and_return("status" => "ahead")
        allow(GitHub::API).to receive(:open_rest).with("#{api}/compare/#{limited_fix}...#{release}?per_page=1") do
          raise GitHub::API::RateLimitExceededError.new("Rate limit exceeded", reset: 0, resource: "core",
                                                       limit: 60)
        end
      end

      it "warns once and keeps the remaining findings", :aggregate_failures do
        scanner = described_class.new([ffmpeg])
        expect(scanner).to receive(:opoo).with(/unverified fixes remain open.*Rate limit exceeded/m).once
        expect(scanner.scan.findings.fetch(0).open.map(&:id)).to eq %w[CVE-LIMITED CVE-UNCHECKED]
      end
    end

    context "with commit-only fixes for an installed release when the release tag has moved" do
      include_context "with commit-only fixes for an installed release"

      before do
        stub_fix_commits(versions, repository, fix_commits)

        test_formula

        allow(GitHub::API).to receive(:open_rest).with(comparison).and_return("status" => "ahead")
        allow(GitHub::API).to receive(:open_rest).with("#{api}/commits/#{pinned}").and_return("sha" => pinned)
        allow(GitHub::API).to receive(:open_rest).with("#{api}/compare/#{fix}...#{pinned}?per_page=1")
                                                 .and_return("status" => "behind")
      end

      let(:pinned) { "b" * 40 }

      let(:test_formula) do
        revision = pinned
        formula("pinned") do
          T.bind(self, T.class_of(Formula))
          url "https://github.com/ffmpeg/ffmpeg.git", tag: "n9.1", revision:
        end
      end

      it "checks the pinned source revision" do
        expect(described_class.new([test_formula]).scan.any_open?).to be true
      end
    end

    context "when only the current recipe pins the installed version and the fixes are commit-only" do
      include_context "with commit-only fixes for an installed release"

      before do
        stub_fix_commits(versions, repository, fix_commits)

        allow(test_formula).to receive_messages(any_installed_prefix:  Pathname("/nonexistent"),
                                                any_installed_version: test_formula.pkg_version)
        allow(GitHub::API).to receive(:open_rest).with("#{api}/commits/#{release}").and_return("sha" => release)
        allow(GitHub::API).to receive(:open_rest).with(comparison).and_return("status" => "ahead")
      end

      let(:test_formula) do
        formula("pinned") do
          T.bind(self, T.class_of(Formula))
          url "https://github.com/ffmpeg/ffmpeg.git", tag: "n9.1", revision: "f" * 40
        end
      end

      it "keeps findings" do
        expect([["#{repository}.git", "9.1"], nil].map do |sbom|
          allow(described_class).to receive(:source_from_sbom).and_return(sbom)
          described_class.new([test_formula]).scan.any_open?
        end).to all(be true)
      end
    end

    context "with a minimum severity" do
      before do
        allow(Homebrew::Vulns::OSV).to receive(:query_batch)
          .and_return([[{ "id" => "CVE-LOW" }, { "id" => "CVE-CRIT" }]])
        allow(Homebrew::Vulns::OSV).to receive(:vulnerability).with("CVE-LOW")
                                                              .and_return(osv_record("CVE-LOW", severity: "LOW"))
      end

      it "excludes lower-severity vulnerabilities" do
        allow(Homebrew::Vulns::OSV).to receive(:vulnerability).with("CVE-CRIT")
                                                              .and_return(osv_record("CVE-CRIT",
                                                                                     severity: "CRITICAL"))

        results = described_class.new([act], min_severity: :high).scan

        expect(results.findings.fetch(0).open.map(&:id)).to eq ["CVE-CRIT"]
      end
    end

    context "with vulnerabilities resolved by formula patches" do
      before do
        allow(Homebrew::Vulns::OSV).to receive(:query_batch)
          .and_return([[{ "id" => "CVE-2016-2399" }, { "id" => "CVE-2024-9999" }]])
        allow(Homebrew::Vulns::OSV).to receive(:vulnerability).with("CVE-2016-2399")
                                                              .and_return(osv_record("CVE-2016-2399"))
        allow(Homebrew::Vulns::OSV).to receive(:vulnerability).with("CVE-2024-9999")
                                                              .and_return(osv_record("CVE-2024-9999"))
      end

      it "moves them into patched", :aggregate_failures do
        results = described_class.new([libquicktime]).scan

        finding = results.findings.fetch(0)
        expect(finding.open.map(&:id)).to eq ["CVE-2024-9999"]
        expect(finding.patched.map(&:id)).to eq ["CVE-2016-2399"]
        expect(results.any_open?).to be true
      end
    end

    context "with vulnerability aliases" do
      before do
        allow(Homebrew::Vulns::OSV).to receive(:query_batch).and_return([[{ "id" => "GHSA-x" }]])
        allow(Homebrew::Vulns::OSV)
          .to receive(:vulnerability).with("GHSA-x").and_return(osv_record("GHSA-x", "aliases" => ["cve-2017-9122"]))
      end

      it "matches patch resolves case-insensitively", :aggregate_failures do
        results = described_class.new([libquicktime]).scan

        expect(results.findings.fetch(0).open).to eq []
        expect(results.findings.fetch(0).patched.map(&:id)).to eq ["GHSA-x"]
        expect(results.any_open?).to be false
      end

      it "matches patches that resolve the GHSA identifier" do
        allow(libquicktime).to receive(:serialized_patches)
          .and_return([{ "resolves" => [{ "type" => "security", "id" => "GHSA-x" }] }])

        expect(described_class.new([libquicktime]).scan.findings.fetch(0).patched.map(&:id)).to eq ["GHSA-x"]
      end
    end

    context "with a core formula" do
      let(:core_thing) do
        formula("thing", tap: CoreTap.instance) do
          T.bind(self, T.class_of(Formula))
          url "https://github.com/owner-a/thing/archive/refs/tags/v1.0.0.tar.gz"
        end
      end

      let(:tap_thing) do
        formula("thing", tap: Tap.fetch("someone", "tap")) do
          T.bind(self, T.class_of(Formula))
          url "https://github.com/owner-b/thing/archive/refs/tags/v2.0.0.tar.gz"
        end
      end

      let(:queried) { [] }

      before do
        allow(Homebrew::Vulns::OSV).to receive(:query_batch) do |packages|
          queried.replace(packages)
          Array.new(packages.size) { [] }
        end
      end

      it "does not conflate formulae with the same short name from different taps", :aggregate_failures do
        expect(core_thing.name).to eq tap_thing.name
        described_class.new([core_thing, tap_thing]).scan
        expect(queried).to eq [
          { ecosystem: "GIT", name: "https://github.com/owner-a/thing", version: "v1.0.0" },
          { ecosystem: "GIT", name: "https://github.com/owner-b/thing", version: "v2.0.0" },
        ]
      end
    end

    it "keeps resolved vulnerabilities in open when ignore_patches is false" do
      allow(Homebrew::Vulns::OSV).to receive(:query_batch).and_return([[{ "id" => "CVE-2016-2399" }]])

      results = described_class.new([libquicktime], ignore_patches: false).scan

      expect([results.findings.fetch(0).open.map(&:id), results.findings.fetch(0).patched])
        .to eq([["CVE-2016-2399"], []])
    end

    it "does not suppress via patches when the scanned keg predates the current recipe" do
      allow(libquicktime).to receive_messages(
        any_installed_prefix:  Pathname("/nonexistent"),
        any_installed_version: PkgVersion.parse("1.2.3"),
        installed_kegs:        [instance_double(Keg, version: PkgVersion.parse("1.2.3"))],
      )
      allow(Homebrew::Vulns::OSV).to receive(:query_batch).and_return([[{ "id" => "CVE-2016-2399" }]])

      results = described_class.new([libquicktime]).scan

      expect([results.findings.fetch(0).open.map(&:id), results.findings.fetch(0).patched])
        .to eq([["CVE-2016-2399"], []])
    end

    context "when the opt-linked keg is old even if the current version is also installed" do
      before do
        allow(libquicktime).to receive_messages(
          any_installed_prefix:      Pathname("/nonexistent"),
          any_installed_version:     PkgVersion.parse("1.2.3"),
          installed_kegs:            [instance_double(Keg, version: PkgVersion.parse("1.2.3")),
                                      instance_double(Keg, version: libquicktime.pkg_version)],
          latest_version_installed?: true,
        )
        allow(Homebrew::Vulns::OSV).to receive(:query_batch).and_return([[{ "id" => "CVE-2016-2399" }]])
      end

      it "does not suppress",
         :aggregate_failures do
        results = described_class.new([libquicktime]).scan

        expect(results.findings.fetch(0).open.map(&:id)).to eq ["CVE-2016-2399"]
        expect(results.findings.fetch(0).patched).to eq []
        expect(results.outdated_without_sbom).to eq ["libquicktime"]
      end
    end

    it "suppresses via patches when the scanned keg matches the current recipe" do
      allow(libquicktime).to receive_messages(
        any_installed_prefix:  Pathname("/nonexistent"),
        any_installed_version: libquicktime.pkg_version,
        installed_kegs:        [instance_double(Keg, version: libquicktime.pkg_version)],
      )
      allow(Homebrew::Vulns::OSV).to receive(:query_batch).and_return([[{ "id" => "CVE-2016-2399" }]])

      results = described_class.new([libquicktime]).scan

      expect(results.findings.fetch(0).patched.map(&:id)).to eq ["CVE-2016-2399"]
    end

    it "suppresses via patches when the formula is not installed at all" do
      allow(libquicktime).to receive(:installed_kegs).and_return([])
      allow(Homebrew::Vulns::OSV).to receive(:query_batch).and_return([[{ "id" => "CVE-2016-2399" }]])

      results = described_class.new([libquicktime]).scan

      expect(results.findings.fetch(0).patched.map(&:id)).to eq ["CVE-2016-2399"]
    end

    def stub_outdated_keg
      allow(act).to receive_messages(
        any_installed_prefix:  installed_prefix,
        any_installed_version: PkgVersion.parse("0.2.80"),
        installed_kegs:        [instance_double(Keg, version: PkgVersion.parse("0.2.80"))],
      )
    end

    context "when an outdated keg is installed" do
      before { stub_outdated_keg }

      it "reports the installed version in findings" do
        allow(Homebrew::Vulns::OSV).to receive(:query_batch).and_return([[{ "id" => "CVE-2024-1111" }]])

        results = described_class.new([act]).scan

        expect([results.findings.fetch(0).version, results.findings.fetch(0).tag]).to eq(["0.2.80", "v0.2.80"])
      end

      it "filters out vulnerabilities that are matched in an open-ended interval when only_fixed is true" do
        reopened_vuln = osv_record("CVE-REOPENED", "affected" => [{
          "ranges" => [{
            "type"   => "SEMVER",
            "events" => [
              { "introduced" => "0" },
              { "fixed" => "0.2.80" },
              { "introduced" => "0.2.83" },
            ],
          }],
        }])

        allow(Homebrew::Vulns::OSV).to receive(:query_batch).and_return([[{ "id" => "CVE-REOPENED" }]])
        allow(Homebrew::Vulns::OSV).to receive(:vulnerability).with("CVE-REOPENED").and_return(reopened_vuln)

        results = described_class.new([act], fix_type: :any).scan

        expect(results.findings).to be_empty
      end

      it "treats a reopened GIT range with no closing fixed event as no fix available" do
        reopened_git_vuln = osv_record("CVE-GIT-REOPENED", "affected" => [{
          "ranges" => [{
            "type"   => "GIT",
            "events" => [
              { "introduced" => "abc1234" },
              { "fixed" => "def5678" },
              { "introduced" => "ghi9012" },
            ],
          }],
        }])

        allow(Homebrew::Vulns::OSV).to receive(:query_batch).and_return([[{ "id" => "CVE-GIT-REOPENED" }]])
        allow(Homebrew::Vulns::OSV).to receive(:vulnerability).with("CVE-GIT-REOPENED").and_return(reopened_git_vuln)

        results = described_class.new([act], fix_type: :any).scan

        expect(results.findings).to be_empty
      end
    end

    context "when an outdated keg is installed with an installed keg" do
      before do
        stub_outdated_keg

        allow(Homebrew::Vulns::OSV).to receive(:query_batch) do |packages|
          queried.replace(packages)
          Array.new(packages.size) { [] }
        end
      end

      let(:queried) { [] }

      it "queries OSV using its SBOM source URL instead of the current formula" do
        described_class.new([act]).scan

        expect(queried).to eq [{ ecosystem: "GIT", name: "https://github.com/nektos/act", version: "v0.2.80" }]
      end
    end

    context "when an outdated keg is installed with an installed tag" do
      before do
        stub_outdated_keg

        allow(Homebrew::Vulns::OSV).to receive(:query_batch).and_return([[{ "id" => "CVE-2024-1111" }]])
        allow(Homebrew::Vulns::OSV).to receive(:vulnerability).with("CVE-2024-1111").and_return(
          osv_record("CVE-2024-1111",
                     "affected" => [{ "ranges" => [{ "type"   => "SEMVER",
                                                     "events" => [{ "introduced" => "0" },
                                                                  { "fixed" => "0.2.81" }] }] }]),
        )
      end

      it "filters affects_version? against the tag" do
        results = described_class.new([act]).scan

        expect(results.findings.fetch(0).open.map(&:id)).to eq ["CVE-2024-1111"]
      end
    end

    context "when an outdated keg is installed and the keg has no SBOM" do
      before do
        stub_outdated_keg

        allow(act).to receive(:any_installed_prefix).and_return(Pathname("/nonexistent"))

        allow(Homebrew::Vulns::OSV).to receive(:query_batch) do |packages|
          queried.replace(packages)
          Array.new(packages.size) { [] }
        end
      end

      let(:queried) { [] }

      it "falls back to the current formula URL" do
        results = described_class.new([act]).scan

        expect([queried, results.outdated_without_sbom])
          .to eq([[{ ecosystem: "GIT", name: "https://github.com/nektos/act", version: "v0.2.84" }], ["act"]])
      end
    end

    context "when an outdated keg is installed and only_fixed is true" do
      before do
        stub_outdated_keg

        no_fix_vuln = osv_record("CVE-NO-FIX", "affected" => [{
          "ranges" => [{
            "type"   => "SEMVER",
            "events" => [{ "introduced" => "0" }],
          }],
        }])
        with_fix_vuln = osv_record("CVE-WITH-FIX", "affected" => [{
          "ranges" => [{
            "type"   => "SEMVER",
            "events" => [{ "introduced" => "0" }, { "fixed" => "1.2.3" }],
          }],
        }])

        allow(Homebrew::Vulns::OSV).to receive(:query_batch)
          .and_return([[{ "id" => "CVE-NO-FIX" }, { "id" => "CVE-WITH-FIX" }]])
        allow(Homebrew::Vulns::OSV).to receive(:vulnerability).with("CVE-NO-FIX").and_return(no_fix_vuln)
        allow(Homebrew::Vulns::OSV).to receive(:vulnerability).with("CVE-WITH-FIX").and_return(with_fix_vuln)
      end

      it "filters out vulnerabilities that do not have a fix available" do
        results = described_class.new([act], fix_type: :any).scan

        expect(results.findings.fetch(0).open.map(&:id)).to eq ["CVE-WITH-FIX"]
      end
    end

    context "when an outdated keg is installed and except_fixed is true" do
      before do
        stub_outdated_keg

        no_fix_vuln = osv_record("CVE-NO-FIX", "affected" => [{
          "ranges" => [{
            "type"   => "SEMVER",
            "events" => [{ "introduced" => "0" }],
          }],
        }])
        with_fix_vuln = osv_record("CVE-WITH-FIX", "affected" => [{
          "ranges" => [{
            "type"   => "SEMVER",
            "events" => [{ "introduced" => "0" }, { "fixed" => "1.2.3" }],
          }],
        }])

        allow(Homebrew::Vulns::OSV).to receive(:query_batch)
          .and_return([[{ "id" => "CVE-NO-FIX" }, { "id" => "CVE-WITH-FIX" }]])
        allow(Homebrew::Vulns::OSV).to receive(:vulnerability).with("CVE-NO-FIX").and_return(no_fix_vuln)
        allow(Homebrew::Vulns::OSV).to receive(:vulnerability).with("CVE-WITH-FIX").and_return(with_fix_vuln)
      end

      it "filters out vulnerabilities that do have a fix available" do
        results = described_class.new([act], fix_type: :none).scan

        expect(results.findings.fetch(0).open.map(&:id)).to eq ["CVE-NO-FIX"]
      end
    end

    context "when an outdated keg is installed with released and patch fix options" do
      before do
        stub_outdated_keg

        released_fix_vuln = osv_record("CVE-RELEASED", "affected" => [{
          "ranges" => [{
            "type"   => "SEMVER",
            "events" => [{ "introduced" => "0" }, { "fixed" => "1.2.3" }],
          }],
        }])
        patch_fix_vuln = osv_record("CVE-PATCH", "affected" => [{
          "ranges" => [{
            "type"   => "GIT",
            "events" => [{ "introduced" => "0" }, { "fixed" => "def456" }],
          }],
        }])

        allow(Homebrew::Vulns::OSV).to receive(:query_batch)
          .and_return([[{ "id" => "CVE-RELEASED" }, { "id" => "CVE-PATCH" }]])
        allow(Homebrew::Vulns::OSV).to receive(:vulnerability).with("CVE-RELEASED").and_return(released_fix_vuln)
        allow(Homebrew::Vulns::OSV).to receive(:vulnerability).with("CVE-PATCH").and_return(patch_fix_vuln)
      end

      let(:r_only) { described_class.new([act], fix_type: :released).scan }

      it "filters vulnerabilities", :aggregate_failures do
        expect(r_only.findings.fetch(0).open.map(&:id)).to eq ["CVE-RELEASED"]

        r_except = described_class.new([act], fix_type: :unreleased).scan
        expect(r_except.findings.fetch(0).open.map(&:id)).to eq ["CVE-PATCH"]

        p_only = described_class.new([act], fix_type: :patch).scan
        expect(p_only.findings.fetch(0).open.map(&:id)).to eq ["CVE-PATCH"]
      end
    end
  end
end
