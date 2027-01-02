# typed: true
# frozen_string_literal: true

require "vulns/osv_export"

RSpec.describe Homebrew::Vulns::OsvExport do
  def report_time = Time.utc(2026, 6, 28, 12, 0, 0)

  sig { returns(Formula) }
  subject(:nvi) do
    formula("nvi") do
      T.bind(self, T.class_of(Formula))
      url "https://deb.debian.org/debian/pool/main/n/nvi/nvi_1.81.6.orig.tar.gz"
      version "1.81.6"
      revision 6
      patch :p0 do
        file "Patches/nvi/patch-common__db.h"
      end
      patch do
        url "https://deb.debian.org/debian/pool/main/n/nvi/nvi_1.81.6-17.debian.tar.xz"
        sha256 "abc"
        type :backport
        apply "patches/31regex_heap_overflow.patch"
        resolves "CVE-2015-2305"
      end
    end
  end

  let(:libquicktime) do
    formula("libquicktime") do
      T.bind(self, T.class_of(Formula))
      url "https://downloads.sourceforge.net/project/libquicktime/libquicktime-1.2.4.tar.gz"
      revision 5
      patch do
        url "https://deb.debian.org/debian/pool/main/libq/libquicktime/libquicktime_1.2.4-12.debian.tar.xz"
        sha256 "abc"
        resolves "CVE-2016-2399", "CVE-2017-9122"
      end
    end
  end

  describe ".ranges_terminal?" do
    it "accepts every OSV terminal event and rejects open or malformed ranges", :aggregate_failures do
      %w[fixed last_affected limit].each do |terminal|
        ranges = [{ "events" => [{ "introduced" => "0" }, { terminal => "2.0" }] }]
        expect(described_class.ranges_terminal?(ranges)).to be true
      end

      expect(described_class.ranges_terminal?([{ "events" => [{ "introduced" => "0" }] }])).to be false
      expect(described_class.ranges_terminal?([])).to be false
      expect(described_class.ranges_terminal?([{ "events" => [] }])).to be false
      wildcard = [{ "events" => [{ "introduced" => "1.0" }, { "limit" => "*" }] }]
      expect(described_class.ranges_terminal?(wildcard)).to be false
      expect(described_class.ranges_open?(wildcard)).to be true
    end
  end

  describe ".fixed_follows?" do
    it "rejects a boundary that cannot be compared with a reviewed open range", :aggregate_failures do
      open_range = ->(introduced) { [{ "type" => "ECOSYSTEM", "events" => [{ "introduced" => introduced }] }] }

      expect(described_class.fixed_follows?(open_range.call("1.0"), "2.0")).to be true
      expect(described_class.fixed_follows?(open_range.call("1.0"), "")).to be false
      expect(described_class.fixed_follows?(open_range.call(""), "2.0")).to be false
    end
  end

  describe ".reintroduction_follows?" do
    it "rejects a boundary that cannot be compared with a reviewed terminal range", :aggregate_failures do
      closed_range = lambda do |fixed|
        [{ "type" => "ECOSYSTEM", "events" => [{ "introduced" => "0" }, { "fixed" => fixed }] }]
      end

      expect(described_class.reintroduction_follows?(closed_range.call("1.0"), "2.0")).to be true
      expect(described_class.reintroduction_follows?(closed_range.call("1.0"), "")).to be false
      expect(described_class.reintroduction_follows?(closed_range.call(""), "2.0")).to be false
    end
  end

  describe ".merge_existing" do
    it "replaces an existing record that is not valid JSON" do
      path = (mktmpdir/"BREW-x-CVE-1.json").to_s
      File.write(path, "not JSON")
      record = { id: "BREW-x-CVE-1" }

      expect(described_class.merge_existing(path, record)).to eq(record)
    end

    it "replaces a reviewed range that is not a mapping with the incoming range" do
      path = (mktmpdir/"BREW-x-CVE-1.json").to_s
      File.write(path, JSON.generate({ "id" => "BREW-x-CVE-1", "affected" => [{ "ranges" => ["unreviewed"] }] }))
      range = { type: "ECOSYSTEM", events: [{ introduced: "0" }, { fixed: "2.0" }] }
      incoming = { id: "BREW-x-CVE-1", affected: [{ ranges: [range] }] }

      merged = described_class.merge_existing(path, incoming, close_open_ranges: true, initial_introduction: true)

      expect(merged&.dig(:affected, 0, :ranges)).to eq [range]
    end

    context "without truncating it or closing reviewed open ranges" do
      let(:dir) { mktmpdir.to_s }

      let(:path) { File.join(dir, "BREW-x-CVE-1.json") }

      let(:reviewed) { [{ "introduced" => "2.5" }] }

      it "repairs split initial history" do
        File.write(path, JSON.generate({
          "id" => "BREW-x-CVE-1", "affected" => [{ "ranges" => [
            { "type" => "ECOSYSTEM", "events" => reviewed },
            { "type" => "ECOSYSTEM", "events" => [] },
          ] }]
        }))
        events = [{ introduced: "1.0" }, { fixed: "2.0" }, { introduced: "3.0" }]
        incoming = { id: "BREW-x-CVE-1", affected: [{ ranges: [{ type: "ECOSYSTEM", events: }] }] }
        merged = described_class.merge_existing(path, incoming, close_open_ranges: true, initial_introduction: true)

        expect(JSON.parse(JSON.generate(merged))&.dig("affected", 0, "ranges")).to eq [
          { "type" => "ECOSYSTEM", "events" => reviewed },
          { "type" => "ECOSYSTEM", "events" => JSON.parse(JSON.generate(events)) },
        ]
      end
    end

    context "with a complete incoming history" do
      let(:path) do
        dir = mktmpdir.to_s
        File.join(dir, "BREW-x-CVE-1.json")
      end

      it "retains more than one reviewed-range transition" do
        File.write(path, JSON.generate({
          "id" => "BREW-x-CVE-1", "affected" => [{ "ranges" => [{ "type" => "ECOSYSTEM", "events" => [
            { "introduced" => "0" }, { "fixed" => "1.0" }
          ] }] }]
        }))
        events = [{ introduced: "1.5" }, { fixed: "2.0" }, { introduced: "3.0" }]
        incoming = { id: "BREW-x-CVE-1", affected: [{ ranges: [{ type: "ECOSYSTEM", events: }] }] }

        expect(described_class.merge_existing(path, incoming, close_open_ranges: true)).to be_nil
      end
    end

    context "with a nonzero initial introduction" do
      let(:path) do
        dir = mktmpdir.to_s
        File.join(dir, "BREW-x-CVE-1.json")
      end

      it "repairs an unreviewed range" do
        File.write(path, JSON.generate({
          "id"       => "BREW-x-CVE-1",
          "affected" => [{ "ranges" => [{ "type" => "ECOSYSTEM", "events" => [] }] }],
        }))
        incoming = {
          id:       "BREW-x-CVE-1",
          affected: [{ ranges: [{ type: "ECOSYSTEM", events: [{ introduced: "1.0" }, { fixed: "2.0" }] }] }],
        }

        merged = described_class.merge_existing(path, incoming, close_open_ranges: true, initial_introduction: true)

        expect(JSON.parse(JSON.generate(merged))&.dig("affected", 0, "ranges", 0, "events"))
          .to eq([{ "introduced" => "1.0" }, { "fixed" => "2.0" }])
      end
    end

    context "without discarding valid reviewed ranges" do
      let(:path) do
        dir = mktmpdir.to_s
        File.join(dir, "BREW-x-CVE-1.json")
      end

      it "repairs invalid ranges individually" do
        File.write(path, JSON.generate({
          "id"       => "BREW-x-CVE-1",
          "affected" => [{
            "ranges" => [
              { "type" => "ECOSYSTEM", "events" => [{ "introduced" => "1.0" }] },
              { "type" => "ECOSYSTEM", "events" => [] },
            ],
          }],
        }))
        incoming = {
          id:       "BREW-x-CVE-1",
          affected: [{
            ranges: [{ type: "ECOSYSTEM", events: [{ introduced: "0" }, { fixed: "2.0" }] }],
          }],
        }

        merged = described_class.merge_existing(path, incoming, close_open_ranges: true)
        ranges = JSON.parse(JSON.generate(merged)).dig("affected", 0, "ranges")

        expect(ranges).to eq [
          { "type" => "ECOSYSTEM", "events" => [{ "introduced" => "1.0" }, { "fixed" => "2.0" }] },
          { "type" => "ECOSYSTEM", "events" => [{ "introduced" => "0" }, { "fixed" => "2.0" }] },
        ]
      end
    end

    test_each([false, true].product([false, true])) do |(terminal, fixed)|
      context "without reopening reviewed history (terminal: #{terminal}, fixed: #{fixed})" do
        let!(:path) { File.join(mktmpdir.to_s, "BREW-x-CVE-1.json") }

        let(:reviewed) { T.let([{ "introduced" => "1.0" }], T::Array[T::Hash[String, String]]) }

        let(:events) { T.let([{ introduced: "1.5" }], T::Array[T::Hash[Symbol, String]]) }

        before do
          reviewed << { "fixed" => "1.8" } if terminal
          File.write(path, JSON.generate({
            "id"       => "BREW-x-CVE-1",
            "affected" => [{ "ranges" => [
              { "type" => "ECOSYSTEM", "events" => reviewed },
              { "type" => "ECOSYSTEM", "events" => [] },
            ] }],
          }))

          events << { fixed: "2.0" } if fixed
        end

        it "repairs mixed ranges" do
          incoming = {
            id:       "BREW-x-CVE-1",
            affected: [{ ranges: [{ type: "ECOSYSTEM", events: }] }],
          }

          merged = described_class.merge_existing(path, incoming, close_open_ranges: true, initial_introduction: true)
          reviewed << { "fixed" => "2.0" } if fixed && !terminal

          expect(JSON.parse(JSON.generate(merged))&.dig("affected", 0, "ranges")).to eq [
            { "type" => "ECOSYSTEM", "events" => reviewed },
            { "type" => "ECOSYSTEM", "events" => JSON.parse(JSON.generate(events)) },
          ]
        end
      end
    end

    context "with an initial repair whose fixed boundary precedes a reviewed open range" do
      let(:path) do
        dir = mktmpdir.to_s
        File.join(dir, "BREW-x-CVE-1.json")
      end

      it "rejects the repair" do
        File.write(path, JSON.generate({
          "id"       => "BREW-x-CVE-1",
          "affected" => [{ "ranges" => [
            { "type" => "ECOSYSTEM", "events" => [{ "introduced" => "2.0" }] },
            { "type" => "ECOSYSTEM", "events" => [] },
          ] }],
        }))
        incoming = {
          id:       "BREW-x-CVE-1",
          affected: [{ ranges: [{ type: "ECOSYSTEM", events: [{ introduced: "1.5" }, { fixed: "2.0" }] }] }],
        }

        expect(described_class.merge_existing(path, incoming, close_open_ranges: true, initial_introduction: true))
          .to be_nil
      end
    end

    def reintroduced_advisory
      {
        id:       "BREW-x-CVE-1",
        affected: [{
          ranges:             [{ type: "ECOSYSTEM", events: [{ introduced: "2.0" }] }],
          ecosystem_specific: { range_state: "affected" },
        }],
      }
    end

    test_each(%w[fixed last_affected limit]) do |terminal|
      context "with a range closed by #{terminal}" do
        let(:path) { (mktmpdir/"BREW-x-CVE-1.json").to_s }

        before do
          File.write(path, JSON.generate({
            "id"       => "BREW-x-CVE-1",
            "affected" => [{
              "ranges"             => [{ "type" => "ECOSYSTEM", "events" => [
                { "introduced" => "0" }, { terminal => "1.0" }
              ] }],
              "ecosystem_specific" => { "range_state" => "fixed" },
            }],
          }))
        end

        it "reopens it exactly once on reintroduction" do
          merged = described_class.merge_existing(path, reintroduced_advisory, close_open_ranges: true)
          events = [{ "introduced" => "0" }, { terminal => "1.0" }, { "introduced" => "2.0" }]
          File.write(path, JSON.generate(merged))
          repeated = described_class.merge_existing(path, reintroduced_advisory, close_open_ranges: true)
          expect([JSON.parse(File.read(path)).dig("affected", 0, "ranges", 0, "events"),
                  repeated]).to eq([events, nil])
        end
      end
    end

    it "allows a reintroduction at an exclusive limit but not an inclusive boundary" do
      outcomes = %w[fixed last_affected limit].to_h do |terminal|
        ranges = [{ "type" => "ECOSYSTEM", "events" => [
          { "introduced" => "0" }, { terminal => "2.0" }
        ] }]
        [terminal, described_class.reintroduction_follows?(ranges, "2.0")]
      end

      expect(outcomes).to eq("fixed" => false, "last_affected" => false, "limit" => true)
    end

    context "with multiple range types" do
      let(:dir) { mktmpdir.to_s }

      let(:path) { File.join(dir, "BREW-x-CVE-1.json") }

      let(:git_events) { [{ "introduced" => "a" * 40 }, { "fixed" => "b" * 40 }] }

      it "adds Homebrew version events only to ECOSYSTEM ranges", :aggregate_failures do
        File.write(path, JSON.generate({
          "id"       => "BREW-x-CVE-1",
          "affected" => [{
            "ranges" => [
              { "type" => "ECOSYSTEM", "events" => [{ "introduced" => "0" }, { "fixed" => "1.0" }] },
              { "type" => "GIT", "events" => git_events },
            ],
          }],
        }))
        incoming = {
          id:       "BREW-x-CVE-1",
          affected: [{ ranges: [{ type: "ECOSYSTEM", events: [{ introduced: "2.0" }] }] }],
        }

        merged = JSON.parse(JSON.generate(described_class.merge_existing(path, incoming, close_open_ranges: true)))
        expect(merged.dig("affected", 0, "ranges", 0, "events").last).to eq("introduced" => "2.0")
        expect(merged.dig("affected", 0, "ranges", 1, "events")).to eq git_events
      end
    end

    context "with a reintroduction not following the reviewed terminal boundary" do
      let!(:path) do
        dir = mktmpdir.to_s
        File.join(dir, "BREW-x-CVE-1.json")
      end

      it "rejects the reintroduction", :aggregate_failures do
        existing = {
          "id"       => "BREW-x-CVE-1",
          "affected" => [{
            "ranges" => [{ "type" => "ECOSYSTEM", "events" => [
              { "introduced" => "0" }, { "fixed" => "2.0" }
            ] }],
          }],
        }
        File.write(path, JSON.generate(existing))
        incoming = {
          id:       "BREW-x-CVE-1",
          affected: [{ ranges: [{ type: "ECOSYSTEM", events: [{ introduced: "1.5" }] }] }],
        }

        expect(described_class.merge_existing(path, incoming, close_open_ranges: true)).to be_nil
        expect(JSON.parse(File.read(path))).to eq existing
      end
    end

    context "with a fixed boundary not following every open range" do
      let(:outcomes) do
        ["1.5", "2.0"].map do |introduced|
          Dir.mktmpdir do |dir|
            path = File.join(dir, "BREW-x-CVE-1.json")
            existing = {
              "id"       => "BREW-x-CVE-1",
              "affected" => [{
                "ranges" => [
                  { "type" => "ECOSYSTEM", "events" => [
                    { "introduced" => "1.0" }, { "limit" => "*" }
                  ] },
                  { "type" => "ECOSYSTEM", "events" => [{ "introduced" => introduced }] },
                ],
              }],
            }
            File.write(path, JSON.generate(existing))
            incoming = {
              id:       "BREW-x-CVE-1",
              affected: [{ ranges: [{ type: "ECOSYSTEM", events: [
                { introduced: "0" }, { fixed: "1.5" }
              ] }] }],
            }

            merged = described_class.merge_existing(path, incoming, close_open_ranges: true)
            [merged.nil?, JSON.parse(File.read(path)) == existing]
          end
        end
      end

      it "rejects the boundary" do
        expect(outcomes).to eq [[true, true], [true, true]]
      end
    end

    context "with a mixed range set" do
      let(:path) do
        dir = mktmpdir.to_s
        File.join(dir, "BREW-x-CVE-1.json")
      end

      it "refreshes metadata and reopens only terminal ranges" do
        File.write(path, JSON.generate({
          "id"       => "BREW-x-CVE-1",
          "summary"  => "stale",
          "upstream" => ["GHSA-a"],
          "affected" => [{
            "ranges" => [
              { "type" => "ECOSYSTEM", "events" => [
                { "introduced" => "0" }, { "fixed" => "1.0" }
              ] },
              { "type" => "ECOSYSTEM", "events" => [
                { "introduced" => "2.0" }, { "limit" => "*" }
              ] },
            ],
          }],
        }))
        incoming = {
          id:       "BREW-x-CVE-1",
          summary:  "fresh",
          upstream: ["GHSA-a", "CVE-1"],
          affected: [{ ranges: [{ type: "ECOSYSTEM", events: [{ introduced: "3.0" }] }] }],
        }

        merged = JSON.parse(JSON.generate(described_class.merge_existing(path, incoming, close_open_ranges: true)))
        expect(merged.values_at("summary", "upstream", "affected")).to eq [
          "fresh",
          ["GHSA-a", "CVE-1"],
          [{ "ranges" => [
            { "type" => "ECOSYSTEM", "events" => [
              { "introduced" => "0" }, { "fixed" => "1.0" }, { "introduced" => "3.0" }
            ] },
            { "type" => "ECOSYSTEM", "events" => [
              { "introduced" => "2.0" }, { "limit" => "*" }
            ] },
          ] }],
        ]
      end
    end

    context "when closing an open range" do
      let(:path) do
        dir = mktmpdir.to_s
        File.join(dir, "BREW-x-CVE-1.json")
      end

      it "replaces an unbounded wildcard limit" do
        File.write(path, JSON.generate({
          "id"       => "BREW-x-CVE-1",
          "affected" => [{
            "ranges" => [{ "type" => "ECOSYSTEM", "events" => [
              { "introduced" => "1.0" }, { "limit" => "*" }
            ] }],
          }],
        }))
        incoming = {
          id:       "BREW-x-CVE-1",
          affected: [{ ranges: [{ type: "ECOSYSTEM", events: [
            { introduced: "0" }, { fixed: "2.0" }
          ] }] }],
        }

        merged = described_class.merge_existing(path, incoming, close_open_ranges: true)
        events = JSON.parse(JSON.generate(merged)).dig("affected", 0, "ranges", 0, "events")
        expect(events).to eq([{ "introduced" => "1.0" }, { "fixed" => "2.0" }])
      end
    end

    it "replaces an existing record that is not a JSON object" do
      path = File.join(mktmpdir.to_s, "BREW-x-CVE-1.json")
      File.write(path, "[]")
      incoming = { id: "BREW-x-CVE-1" }

      expect(described_class.merge_existing(path, incoming)).to eq incoming
    end
  end

  describe ".record_for" do
    it "builds a minimal record without upstream data", :aggregate_failures do
      record = described_class.record_for(nvi, "CVE-2015-2305", now: report_time)
      expect(record).to include({
        schema_version: "1.7.3", id: "BREW-nvi-CVE-2015-2305",
        published: "2026-06-28T12:00:00Z", modified: "2026-06-28T12:00:00Z",
        upstream: ["CVE-2015-2305"], database_specific: { source: "generated" }
      })
      expect(record).not_to have_key(:summary)
      expect(record).not_to have_key(:references)
    end

    it "populates affected package and range", :aggregate_failures do
      affected = described_class.record_for(nvi, "CVE-2015-2305", now: report_time)[:affected].first

      expect(affected[:package][:ecosystem]).to eq "Homebrew"
      expect(affected[:package][:name]).to eq "nvi"
      expect(affected[:package][:purl]).to eq "pkg:brew/nvi"
      expect(affected[:ranges].first[:events]).to eq [{ introduced: "0" }, { fixed: "1.81.6_6" }]
    end

    it "lists only the patches that resolve the given id in ecosystem_specific", :aggregate_failures do
      eco = described_class.record_for(nvi, "CVE-2015-2305", now: report_time).dig(:affected, 0, :ecosystem_specific)

      expect(eco[:fix]).to eq "patch"
      expect(eco[:patches]).to eq [
        {
          type:  "backport",
          url:   "https://deb.debian.org/debian/pool/main/n/nvi/nvi_1.81.6-17.debian.tar.xz",
          apply: ["patches/31regex_heap_overflow.patch"],
        },
      ]
    end

    context "with a local patch" do
      let(:f) do
        formula("x") do
          T.bind(self, T.class_of(Formula))
          url "https://example.com/x-1.0.tar.gz"
          patch do
            file "Patches/x/fix.patch"
            resolves "CVE-2024-0001"
          end
          patch do
            url "https://example.com/x/fix.patch"
            sha256 "abc"
            resolves "CVE-2024-0001"
          end
        end
      end

      it "emits file for local patches and drops entries with no locator" do
        patches = f.serialized_patches + [{ "resolves" => [{ "type" => "security", "id" => "CVE-2024-0001" }] }]

        refs = described_class.record_for(f, "CVE-2024-0001", patches:, now: report_time)
                              .dig(:affected, 0, :ecosystem_specific, :patches)

        expect(refs).to eq [{ file: "Patches/x/fix.patch" }, { url: "https://example.com/x/fix.patch" }]
      end
    end

    it "reads the given patches list rather than the formula's own serialized_patches" do
      f = formula("x", url: "https://example.com/x-1.0.tar.gz")
      linux_only = [{ "url"      => "https://example.com/linux.patch",
                      "resolves" => [{ "type" => "security", "id" => "CVE-2024-0003" }] }]

      eco = described_class.record_for(f, "CVE-2024-0003", patches: linux_only, now: report_time)
                           .dig(:affected, 0, :ecosystem_specific)

      expect(eco[:patches]).to eq [{ url: "https://example.com/linux.patch" }]
    end

    it "merges upstream summary, details, aliases, severity and references" do
      upstream = {
        "summary"    => "Integer overflow in regcomp",
        "details"    => "Long description.",
        "aliases"    => ["GHSA-aaaa-bbbb-cccc"],
        "severity"   => [{ "type" => "CVSS_V3", "score" => "CVSS:3.1/AV:N/AC:L/PR:N/UI:N/S:U/C:N/I:N/A:H" }],
        "references" => [{ "type" => "ADVISORY", "url" => "https://bugs.debian.org/778412" }],
      }

      record = described_class.record_for(nvi, "CVE-2015-2305", upstream:, now: report_time)

      expect(record).to include(
        summary:    "Integer overflow in regcomp",
        details:    "Long description.",
        upstream:   eq(["CVE-2015-2305", "GHSA-aaaa-bbbb-cccc"]),
        severity:   eq(upstream["severity"]),
        references: eq(upstream["references"]),
      )
    end

    it "deduplicates references that differ only by percent-encoding, preserving distinct types" do
      upstream = {
        "references" => [
          { "type" => "WEB", "url" => "https://lists.example.org/announce%40lists/msg" },
          { "type" => "WEB", "url" => "https://lists.example.org/announce@lists/msg" },
          { "type" => "REPORT", "url" => "https://bugs.example.org/+bug/1" },
          { "type" => "ADVISORY", "url" => "https://bugs.example.org/+bug/1" },
        ],
      }

      record = described_class.record_for(nvi, "CVE-2015-2305", upstream:, now: report_time)

      expect(record[:references]).to eq [
        { "type" => "WEB", "url" => "https://lists.example.org/announce%40lists/msg" },
        { "type" => "REPORT", "url" => "https://bugs.example.org/+bug/1" },
        { "type" => "ADVISORY", "url" => "https://bugs.example.org/+bug/1" },
      ]
    end

    context "with an @ in the name" do
      let(:affected) do
        glibc = formula("glibc@2.13") do
          T.bind(self, T.class_of(Formula))
          url "https://ftp.gnu.org/gnu/glibc/glibc-2.13.tar.gz"
          patch do
            url "https://example.com/fix.patch"
            sha256 "abc"
            resolves "CVE-2024-2961"
          end
        end

        described_class.record_for(glibc, "CVE-2024-2961", now: report_time).dig(:affected, 0)
      end

      it "percent-encodes @ only in the purl" do
        expect([affected[:package][:purl], affected[:package][:name]]).to eq(["pkg:brew/glibc%402.13", "glibc@2.13"])
      end
    end

    context "with a plus sign in the name" do
      let(:affected) do
        libsigcxx = formula("libsigc++") do
          T.bind(self, T.class_of(Formula))
          url "https://download.gnome.org/sources/libsigc++/3.6/libsigc++-3.6.0.tar.xz"
          patch do
            url "https://example.com/fix.patch"
            sha256 "abc"
            resolves "CVE-2024-0002"
          end
        end

        described_class.record_for(libsigcxx, "CVE-2024-0002", now: report_time).dig(:affected, 0)
      end

      it "percent-encodes + in the purl" do
        expect([affected[:package][:purl], affected[:package][:name]]).to eq(["pkg:brew/libsigc%2B%2B", "libsigc++"])
      end
    end

    it "uses an explicit fixed boundary over the current pkg_version" do
      events = described_class.record_for(nvi, "CVE-2015-2305", fixed: "1.81.6_3", now: report_time)
                              .dig(:affected, 0, :ranges, 0, :events)

      expect(events[1]).to eq({ fixed: "1.81.6_3" })
    end

    context "when revision is zero" do
      let(:events) do
        f = formula("x") do
          T.bind(self, T.class_of(Formula))
          url "https://example.com/x-1.0.tar.gz"
          patch do
            url "https://example.com/fix.patch"
            sha256 "abc"
            resolves "CVE-2024-0001"
          end
        end

        described_class.record_for(f, "CVE-2024-0001", now: report_time).dig(:affected, 0, :ranges, 0, :events)
      end

      it "omits the revision suffix" do
        expect(events[1]).to eq({ fixed: "1.0" })
      end
    end
  end

  describe ".run" do
    context "with multiple formula and CVE pairs" do
      let(:dir) { mktmpdir.to_s }

      let(:annotated) { [[nvi, nvi.serialized_patches], [libquicktime, libquicktime.serialized_patches]] }

      let(:written) { described_class.run(annotated, dir, now: report_time) }

      before do
        allow(Homebrew::Vulns::OSV).to receive(:vulnerability).and_return({})

        dir
      end

      it "writes one file per pair", :aggregate_failures do
        expect(written.map { |p| File.basename(p) }.sort).to eq [
          "BREW-libquicktime-CVE-2016-2399.json",
          "BREW-libquicktime-CVE-2017-9122.json",
          "BREW-nvi-CVE-2015-2305.json",
        ]
        written.each do |p|
          record = JSON.parse(File.read(p))
          expect(record["affected"][0]["package"]["ecosystem"]).to eq "Homebrew"
        end
      end
    end

    context "with a mix of new and existing records" do
      let(:calls) { [] }

      let(:dir) { mktmpdir.to_s }

      before do
        allow(Homebrew::Vulns::OSV).to receive(:vulnerability).and_return({})

        first_fixed = lambda { |f, id|
          calls << [f.name, id]
          "1.2.4_2"
        }

        File.write("#{dir}/BREW-libquicktime-CVE-2016-2399.json",
                   JSON.generate(described_class.record_for(libquicktime, "CVE-2016-2399", now: report_time)))

        described_class.run([[libquicktime, libquicktime.serialized_patches]], dir, first_fixed:, now: report_time)
      end

      it "calls first_fixed only for new records", :aggregate_failures do
        expect(calls).to eq [["libquicktime", "CVE-2017-9122"]]
        record = JSON.parse(File.read("#{dir}/BREW-libquicktime-CVE-2017-9122.json"))
        expect(record["affected"][0]["ranges"][0]["events"][1]).to eq({ "fixed" => "1.2.4_2" })
      end
    end

    it "falls back to pkg_version when first_fixed returns nil" do
      allow(Homebrew::Vulns::OSV).to receive(:vulnerability).and_return({})

      dir = mktmpdir.to_s
      described_class.run([[nvi, nvi.serialized_patches]], dir, first_fixed: ->(_f, _id) {}, now: report_time)

      record = JSON.parse(File.read("#{dir}/BREW-nvi-CVE-2015-2305.json"))
      expect(record["affected"][0]["ranges"][0]["events"][1]).to eq({ "fixed" => "1.81.6_6" })
    end

    it "replaces a truncated record using the boundary from the formula history" do
      allow(Homebrew::Vulns::OSV).to receive(:vulnerability).and_return({})

      path = (mktmpdir/"BREW-nvi-CVE-2015-2305.json").to_s
      File.write(path, "{")
      described_class.run([[nvi, nvi.serialized_patches]], File.dirname(path),
                          first_fixed: ->(_f, _id) { "1.81.6_2" }, now: report_time)

      record = JSON.parse(File.read(path))
      expect(record["affected"][0]["ranges"][0]["events"][1]).to eq({ "fixed" => "1.81.6_2" })
    end

    context "when formula history is unavailable" do
      let(:dir) { mktmpdir.to_s }

      before { allow(Homebrew::Vulns::OSV).to receive(:vulnerability).and_return({}) }

      it "skips a new record" do
        written = described_class.run(
          [[nvi, nvi.serialized_patches]], dir,
          first_fixed: ->(_f, _id) { :history_unavailable }, now: report_time
        )

        expect([written, Dir.children(dir)]).to eq [[], []]
      end

      test_each_hash({ "is not a JSON object" => "[]", "is truncated" => "{" }) do |problem, content|
        it "keeps an existing file that #{problem}" do
          path = "#{dir}/BREW-nvi-CVE-2015-2305.json"
          File.write(path, content)

          written = described_class.run(
            [[nvi, nvi.serialized_patches]], dir,
            first_fixed: ->(_f, _id) { :history_unavailable }, now: report_time
          )

          expect([written, File.read(path)]).to eq [[], content]
        end
      end
    end

    it "rejects an unknown first-fixed result" do
      allow(Homebrew::Vulns::OSV).to receive(:vulnerability).and_return({})

      dir = mktmpdir.to_s
      expect do
        described_class.run([[nvi, nvi.serialized_patches]], dir, first_fixed: lambda { |_f, _id|
          :future_result
        }, now: report_time)
      end.to raise_error(TypeError, /unexpected first-fixed result: :future_result/)
    end

    context "when shared across formulae" do
      let!(:shared) do
        [{ "url"      => "https://example.com/fix.patch",
           "resolves" => [{ "type" => "security", "id" => "CVE-2024-9999" }] }]
      end

      let!(:a) { formula("a", url: "https://example.com/a-1.0.tar.gz") }

      let!(:b) { formula("b", url: "https://example.com/b-1.0.tar.gz") }

      it "fetches each upstream vuln id once, even", :aggregate_failures do
        expect(Homebrew::Vulns::OSV).to receive(:vulnerability).with("CVE-2024-9999").once.and_return({})

        dir = mktmpdir.to_s
        written = described_class.run([[a, shared], [b, shared]], dir, now: report_time)
        expect(written.map { |p| File.basename(p) }.sort)
          .to eq ["BREW-a-CVE-2024-9999.json", "BREW-b-CVE-2024-9999.json"]
      end
    end

    context "when the upstream fetch fails" do
      let(:dir) { mktmpdir.to_s }

      before { allow(Homebrew::Vulns::OSV).to receive(:vulnerability).and_raise(Homebrew::Vulns::OSV::ApiError) }

      it "leaves a truncated record untouched and exports later records", :aggregate_failures do
        path = "#{dir}/BREW-libquicktime-CVE-2016-2399.json"
        File.write(path, "{")

        written = described_class.run([[libquicktime, libquicktime.serialized_patches]], dir, now: report_time)

        expect(File.read(path)).to eq "{"
        expect(written.map { |file| File.basename(file) }).to eq ["BREW-libquicktime-CVE-2017-9122.json"]
      end

      it "still writes a record", :aggregate_failures do
        written = described_class.run([[nvi, nvi.serialized_patches]], dir, now: report_time)

        expect(written.size).to eq 1
        record = JSON.parse(File.read(written.fetch(0)))
        expect(record["upstream"]).to eq ["CVE-2015-2305"]
        expect(record).not_to have_key("summary")
      end
    end
  end

  describe ".run with an existing record on disk" do
    let(:earlier) { Time.utc(2026, 6, 1, 0, 0, 0) }
    let(:nvi_bumped) do
      formula("nvi") do
        T.bind(self, T.class_of(Formula))
        url "https://deb.debian.org/debian/pool/main/n/nvi/nvi_1.81.6.orig.tar.gz"
        version "1.81.6"
        revision 7
        patch do
          url "https://deb.debian.org/debian/pool/main/n/nvi/nvi_1.81.6-17.debian.tar.xz"
          sha256 "abc"
          type :backport
          apply "patches/31regex_heap_overflow.patch"
          resolves "CVE-2015-2305"
        end
      end
    end

    before do
      allow(Homebrew::Vulns::OSV).to receive(:vulnerability).and_return({})
    end

    def seed(dir, formula)
      described_class.run([[formula, formula.serialized_patches]], dir, now: earlier)
    end

    context "when core bumps the version" do
      let(:dir) { mktmpdir.to_s }

      before { seed(dir, nvi) }

      it "preserves the existing fixed boundary and published timestamp",
         :aggregate_failures do
        expect(nvi_bumped.pkg_version.to_s).to eq "1.81.6_7"

        described_class.run([[nvi_bumped, nvi_bumped.serialized_patches]], dir, now: report_time)

        record = JSON.parse(File.read("#{dir}/BREW-nvi-CVE-2015-2305.json"))
        expect(record["published"]).to eq "2026-06-01T00:00:00Z"
        expect(record["affected"][0]["ranges"][0]["events"][1]).to eq({ "fixed" => "1.81.6_6" })
      end
    end

    context "when nothing has changed" do
      let(:dir) { mktmpdir.to_s }

      it "does not rewrite", :aggregate_failures do
        seed(dir, nvi)

        written = described_class.run([[nvi, nvi.serialized_patches]], dir, now: report_time)

        expect(written).to eq []
        record = JSON.parse(File.read("#{dir}/BREW-nvi-CVE-2015-2305.json"))
        expect(record["modified"]).to eq "2026-06-01T00:00:00Z"
      end
    end

    context "when refreshed upstream data differs" do
      subject(:written) { described_class.run([[nvi, nvi.serialized_patches]], dir, now: report_time) }

      let(:dir) { mktmpdir.to_s }

      before do
        seed(dir, nvi)
        allow(Homebrew::Vulns::OSV).to receive(:vulnerability).and_return({ "summary" => "New summary" })
      end

      it "updates modified", :aggregate_failures do
        expect(written).to eq ["#{dir}/BREW-nvi-CVE-2015-2305.json"]
        record = JSON.parse(File.read(written.fetch(0)))
        expect(record["summary"]).to eq "New summary"
        expect(record["published"]).to eq "2026-06-01T00:00:00Z"
        expect(record["modified"]).to eq "2026-06-28T12:00:00Z"
      end
    end

    context "when the upstream fetch fails" do
      let!(:dir) { mktmpdir.to_s }

      let(:original) { File.read("#{dir}/BREW-nvi-CVE-2015-2305.json") }

      before do
        allow(Homebrew::Vulns::OSV).to receive(:vulnerability)
          .and_return({ "summary" => "Cached summary", "aliases" => ["GHSA-aaaa-bbbb-cccc"] })
        seed(dir, nvi)
      end

      it "leaves an existing enriched record untouched", :aggregate_failures do
        expect(JSON.parse(original)["summary"]).to eq "Cached summary"

        allow(Homebrew::Vulns::OSV).to receive(:vulnerability).and_raise(Homebrew::Vulns::OSV::ApiError)
        written = described_class.run([[nvi, nvi.serialized_patches]], dir, now: report_time)

        expect(written).to eq []
        expect(File.read("#{dir}/BREW-nvi-CVE-2015-2305.json")).to eq original
      end
    end

    context "when the record predates the published field" do
      let(:record) do
        dir = mktmpdir.to_s
        seed(dir, nvi)
        path = "#{dir}/BREW-nvi-CVE-2015-2305.json"
        legacy = JSON.parse(File.read(path)).tap { |h| h.delete("published") }
        File.write(path, "#{JSON.pretty_generate(legacy)}\n")

        described_class.run([[nvi, nvi.serialized_patches]], dir, now: report_time)

        JSON.parse(File.read(path))
      end

      it "backfills published from an existing modified" do
        expect(record).to include("published" => "2026-06-01T00:00:00Z", "modified" => "2026-06-28T12:00:00Z")
      end
    end

    context "when the existing file has a different key order" do
      let(:dir) { mktmpdir.to_s }

      let(:reordered) { JSON.parse(File.read(path)).sort.reverse.to_h }

      def path = "#{dir}/BREW-nvi-CVE-2015-2305.json"

      before do
        seed(dir, nvi)

        File.write(path, "#{JSON.pretty_generate(reordered)}\n")
      end

      it "does not rewrite", :aggregate_failures do
        expect(reordered.keys.first).to eq "upstream"

        written = described_class.run([[nvi, nvi.serialized_patches]], dir, now: report_time)

        expect(written).to eq []
        expect(JSON.parse(File.read(path))["modified"]).to eq "2026-06-01T00:00:00Z"
      end
    end

    context "with other files in the directory" do
      let(:dir) { mktmpdir.to_s }

      let(:curated) { "#{dir}/BREW-2026-0001.json" }

      before { File.write(curated, JSON.generate(id: "BREW-2026-0001")) }

      it "leaves those files untouched" do
        orphan = "#{dir}/BREW-gone-CVE-2020-0001.json"
        File.write(orphan, JSON.generate(id: "BREW-gone-CVE-2020-0001", database_specific: { source: "generated" }))

        described_class.run([[nvi, nvi.serialized_patches]], dir, now: report_time)

        expect([File.read(curated), File.exist?(orphan)])
          .to match([eq(JSON.generate(id: "BREW-2026-0001")), be(true)])
      end
    end
  end
end
