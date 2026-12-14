# typed: true
# frozen_string_literal: true

require "vulns/output"
require "vulns/scanner"
require "vulns/vulnerability"

RSpec.describe Homebrew::Vulns::Output do
  def vuln(id, severity: "HIGH", summary: nil, aliases: [], fixed: [])
    data = { "id" => id, "aliases" => aliases }
    data["summary"] = summary if summary
    data["database_specific"] = { "severity" => severity } if severity
    data["affected"] = [{ "ranges" => [{ "events" => fixed.map { |v| { "fixed" => v } } }] }] if fixed.any?
    Homebrew::Vulns::Vulnerability.new(data)
  end

  def finding(name:, version:, tag: "v#{version}", repo_url: "https://github.com/x/#{name}", open: [], patched: [])
    Homebrew::Vulns::Scanner::Finding.new(name:, version:, tag:, repo_url:, open:, patched:)
  end

  def results(findings, checked: findings.size, skipped_formulae: [])
    Homebrew::Vulns::Scanner::Results.new(findings:, checked:, skipped_formulae:)
  end

  describe ".text" do
    def render(res, **opts)
      out = +""
      described_class.text(res, io: StringIO.new(out), **opts)
      Tty.strip_ansi(out)
    end

    it "prints a clean message when there are no findings" do
      expect(render(results([]))).to include "No vulnerabilities found."
    end

    it "distinguishes the clean message when only patched findings exist" do
      f = finding(name: "libquicktime", version: "1.2.4", patched: [vuln("CVE-2016-2399")])
      out = render(results([f]))
      expect(out).to include("No open vulnerabilities found.").and exclude("No vulnerabilities found.\n")
    end

    it "lists skipped package names when list_skipped is true" do
      res = Homebrew::Vulns::Scanner::Results.new(findings: [], checked: 1, skipped_formulae: ["aom", "libssh2"])
      out = render(res, list_skipped: true)
      expect(out).to include("(2 packages skipped - no supported source URL):", "  aom\n  libssh2")
    end

    it "prints formula, version, vuln id, severity and summary" do
      f = finding(name: "vim", version: "9.1.2050",
                  open: [vuln("CVE-2024-1234", severity: "HIGH", summary: "Heap overflow")])
      out = render(results([f]))
      expect(out).to include("vim (9.1.2050)", "CVE-2024-1234 (HIGH) - Heap overflow")
    end

    it "prints fixed versions when present" do
      f = finding(name: "vim", version: "9.1.2050",
                  open: [vuln("CVE-2024-1234", fixed: ["v9.1.3000", "v10.0.0"])])
      expect(render(results([f]))).to include "Fixed in: v9.1.3000, v10.0.0"
    end

    it "prints a totals line" do
      f = finding(name: "vim", version: "9.1.2050",
                  open: [vuln("CVE-2024-1111"), vuln("CVE-2024-2222")])
      expect(render(results([f]))).to include "Found 2 vulnerabilities in 1 package"
    end

    it "truncates summaries at max_summary" do
      f = finding(name: "vim", version: "9.1", open: [vuln("CVE-1", summary: "A" * 100)])
      out = render(results([f]), max_summary: 60)
      expect(out).to include("#{"A" * 60}...").and exclude("A" * 100)
    end

    it "disables truncation when max_summary is 0" do
      f = finding(name: "vim", version: "9.1", open: [vuln("CVE-1", summary: "A" * 100)])
      out = render(results([f]), max_summary: 0)
      expect(out).to include("A" * 100).and exclude("A...")
    end

    it "omits the summary segment when the summary is nil", :aggregate_failures do
      f = finding(name: "vim", version: "9.1", open: [vuln("CVE-2024-1234", severity: nil)])
      out = render(results([f]))
      expect(out).to include "CVE-2024-1234 (UNKNOWN)"
      expect(out).not_to match(/CVE-2024-1234 \(UNKNOWN\) - $/)
    end

    it "strips terminal escape sequences from OSV-sourced fields", :aggregate_failures do
      summary = "safe \e[2J\e[31mred\e[0m \e]0;pwned\a c1 \u{009b}2Jblue\u{009d}0;owned\a \rhidden\b text"
      f = finding(name: "vim", version: "9.1",
                  open: [vuln("CVE-2024-1234\e[2J", summary:, fixed: ["1.2.3\e[31m"])])
      out = +""
      described_class.text(results([f]), io: StringIO.new(out), max_summary: 0)
      expect(out).to include "safe red  c1 blue hidden text"
      expect(out).to include "CVE-2024-1234 ("
      expect(out).to include "Fixed in: 1.2.3"
      expect(out).not_to include "\e[2J"
      expect(out).not_to include "\u{009b}"
      expect(out).not_to include "\u{009d}"
      expect(out).not_to include "\r"
      expect(out).not_to include "\b"
      expect(out).not_to include "pwned"
      expect(out).not_to include "owned"
    end

    it "prints a patched summary section" do
      f = finding(name: "libquicktime", version: "1.2.4",
                  open:    [vuln("CVE-2024-9999", severity: "CRITICAL")],
                  patched: [vuln("CVE-2016-2399"), vuln("GHSA-aaaa-bbbb-cccc")])
      out = render(results([f]))
      expect(out)
        .to include("Found 1 vulnerability in 1 package")
        .and include("2 resolved by formula patches")
        .and include("libquicktime: CVE-2016-2399, GHSA-aaaa-bbbb-cccc")
    end

    it "sorts formulae by highest severity first, and vulns within each formula the same" do
      low = finding(name: "aa", version: "1", open: [vuln("CVE-LOW", severity: "LOW")])
      crit = finding(name: "zz", version: "1",
                     open: [vuln("CVE-MED", severity: "MEDIUM"), vuln("CVE-CRIT", severity: "CRITICAL")])
      out = render(results([low, crit]))
      expect([out.index("zz (1)"), out.index("CVE-CRIT")])
        .to match([(be < out.index("aa (1)")), (be < out.index("CVE-MED"))])
    end

    it "reports checked and skipped counts" do
      out = render(results([], checked: 5, skipped_formulae: ["a", "b"]))
      expect(out).to include(
        "Checking 5 packages for vulnerabilities",
        "(2 packages skipped - no supported source URL)",
      )
    end
  end

  describe ".json" do
    def render(res)
      out = +""
      described_class.json(res, io: StringIO.new(out))
      JSON.parse(out)
    end

    it "emits an empty findings array and empty skipped_formulae when there are no findings" do
      expect(render(results([]))).to include(
        "findings" => [], "skipped_formulae" => [], "checked" => 0,
        "complete" => true, "outdated_without_sbom" => [], "unscanned_formulae" => {}
      )
    end

    it "emits one object per finding with vulnerabilities and patched arrays" do
      f = finding(name: "vim", version: "9.1.2050", tag: "v9.1.2050",
                  repo_url: "https://github.com/vim/vim",
                  open:     [vuln("CVE-2024-1234", severity: "HIGH", summary: "Heap overflow",
                                  aliases: ["GHSA-x"], fixed: ["v10.0.0"])],
                  patched:  [vuln("CVE-2016-2399")])
      data = render(results([f]))
      expect(data).to include(
        "findings"         => [
          {
            "formula"         => "vim",
            "version"         => "9.1.2050",
            "tag"             => "v9.1.2050",
            "repo_url"        => "https://github.com/vim/vim",
            "vulnerabilities" => [
              { "id" => "CVE-2024-1234", "severity" => "HIGH", "summary" => "Heap overflow",
                "aliases" => ["GHSA-x"], "fixed_versions" => ["v10.0.0"] },
            ],
            "patched"         => [
              { "id" => "CVE-2016-2399", "severity" => "HIGH", "summary" => nil,
                "aliases" => [], "fixed_versions" => [] },
            ],
          },
        ],
        "skipped_formulae" => [],
      )
    end

    it "emits an empty patched array when nothing is resolved" do
      f = finding(name: "vim", version: "9.1", open: [vuln("CVE-2024-1234")])
      expect(render(results([f])).dig("findings", 0, "patched")).to eq []
    end

    it "marks unsupported-source coverage incomplete" do
      expect(render(results([], skipped_formulae: ["aom"]))["complete"]).to be false
    end

    it "reports missing installed-source evidence" do
      res = Homebrew::Vulns::Scanner::Results.new(findings: [], checked: 1, skipped_formulae: [],
                                                  outdated_without_sbom: ["act"])
      expect(render(res)).to include("complete" => false, "outdated_without_sbom" => ["act"])
    end

    it "includes skipped_formulae in the JSON output" do
      res = Homebrew::Vulns::Scanner::Results.new(findings: [], checked: 1, skipped_formulae: ["aom", "libssh2"])
      expect(render(res)["skipped_formulae"]).to eq ["aom", "libssh2"]
    end
  end
end
