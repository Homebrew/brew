# typed: true
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/advisory-match"

RSpec.describe Homebrew::DevCmd::AdvisoryMatch do
  subject(:requests) do
    formula("requests") do
      T.bind(self, T.class_of(Formula))
      url "https://files.pythonhosted.org/packages/aa/bb/cc/requests-2.31.0.tar.gz"
      head "https://github.com/psf/requests.git"
    end
  end

  def reviewed_git_evidence
    [{
      "strategy"        => "git",
      "ecosystem"       => "GIT",
      "name"            => "https://github.com/psf/requests",
      "key"             => "https://github.com/psf/requests",
      "subject_version" => "2.31.0",
    }]
  end

  before do
    allow(Formulary).to receive(:enable_factory_cache!)
    allow(Formulary).to receive(:from_path).with(requests.path).and_return(requests)
    allow(Homebrew::Vulns::Repology).to receive_messages(
      load:   Homebrew::Vulns::Repology.new({ "meta" => {}, "formulae" => {} }),
      lookup: {},
    )
    allow(Homebrew::Vulns::CPANSec).to receive(:load).and_return(
      Homebrew::Vulns::CPANSec.new({ "meta" => {}, "dists" => {} }),
    )
  end

  it_behaves_like "parseable arguments"

  def cmd_for(*argv, formulae: [requests])
    cmd = described_class.new(argv)
    allow(cmd.args.named).to receive(:to_resolved_formulae).and_return(formulae)
    cmd
  end

  describe "#emit_record" do
    it "leaves protected aliases untouched without fetching history" do
      matcher = instance_double(Homebrew::Vulns::Match, record_id: "protected")
      emitter = instance_double(Homebrew::DevCmd::AdvisoryMatch::Emitter, alias_protected?: true)
      hit = instance_double(Homebrew::Vulns::Match::Hit)
      expect(emitter).not_to receive(:emit)

      cmd_for("requests").emit_record(matcher, requests, hit, nil, emitter, overrides: nil) { raise "History" }
    end
  end

  context "when alias preparation fails" do
    let!(:command) { cmd_for("--no-history", "requests") }

    let!(:emitter) { Homebrew::DevCmd::AdvisoryMatch::Emitter.new }

    before do
      allow(command).to receive(:text_mode?).and_return(false)
      allow(emitter).to receive(:prepare_aliases).and_return(["Conflicting advisory aliases"])
    end

    it "stops record emission", :aggregate_failures do
      expect do
        command.emit_formula_records(instance_double(Homebrew::Vulns::Match), requests, [], emitter,
                                     overrides: nil, latest_macos: :sequoia, rejected_candidates: Set.new,
                                     prefiltered: [])
      end.to output(/Conflicting advisory aliases/).to_stderr
      expect(Homebrew).to have_failed
    end
  end

  def stub_osv_hit(cve, fixed:, aliases: [])
    allow(Homebrew::Vulns::OSV).to receive(:query_batch).and_return([[{ "id" => cve }], []])
    allow(Homebrew::Vulns::OSV).to receive(:vulnerability).with(cve).and_return(
      { "id" => cve, "aliases" => aliases, "summary" => "s",
        "affected" => [{
          "package" => { "ecosystem" => "GIT", "name" => "https://github.com/psf/requests" },
          "ranges"  => [{ "type"   => "ECOSYSTEM",
                          "events" => [{ "introduced" => "0" }, { "fixed" => fixed }] }],
        }] },
    )
  end

  def history_result(introduced: "2.27.0", fixed: "2.28.1", state: :range, reasons: [])
    range = state == :range
    Homebrew::Vulns::Match::ReconciledHistory.new(
      state:, reasons:,
      intervals: range ? [Homebrew::Vulns::Match::Interval.new(introduced:, fixed:)] : []
    )
  end

  context "with --reconcile-history" do
    sig { returns(Homebrew::Vulns::Match) }
    subject(:matcher) { Homebrew::Vulns::Match.new(strict_upstream: true) }

    let(:stored) do
      hit = matcher.advisories_for(requests).fetch(0)
      JSON.parse(JSON.generate(matcher.to_brew_record(requests, hit, now: Time.utc(2020))))
    end

    let(:versions) { instance_double(FormulaVersions) }

    def old_formula = historical_formula("1.0")

    def result = history_result(introduced: "2.20.0", fixed: "2.28.1")

    before do
      stub_osv_hit("CVE-2024-1234", fixed: "2.28.1")
      allow(Formulary).to receive(:from_path).with(requests.path).and_return(requests)
      allow(matcher).to receive(:reconcile_history).and_return(result)
      allow(Homebrew::Vulns::Match).to receive(:new).and_return(matcher)
    end

    def reconcile_record
      Dir.mktmpdir do |dir|
        path = File.join(dir, "#{stored.fetch("id")}.json")
        original = JSON.generate(stored)
        File.write(path, original)
        overrides = File.join(dir, "overrides.yml")
        File.write(overrides, "{}\n")
        cmd_for("requests", "--output", dir, "--overrides", overrides, "--reconcile-history").run
        yield path, original
      end
    end

    def resource_data
      {
        "id" => "CVE-2024-1234", "aliases" => ["GHSA-certifi"],
        "affected" => [{ "package" => { "ecosystem" => "PyPI", "name" => "certifi" },
                         "ranges"  => [{ "type" => "ECOSYSTEM", "events" => [
                           { "introduced" => "0" }, { "fixed" => "1.2" }
                         ] }] }]
      }
    end

    def stored_resource_record
      resource_evidence = Homebrew::Vulns::Match::Evidence.new(
        strategy: :registry, ecosystem: "PyPI", name: "certifi", subject_version: "1.2",
        key: "pkg:pypi/certifi@1.2", resource: "certifi"
      )
      hit = Homebrew::Vulns::Match::Hit.new(vulnerability: Homebrew::Vulns::Vulnerability.new(resource_data),
                                            evidence:      [resource_evidence])
      JSON.parse(JSON.generate(matcher.to_brew_record(requests, hit, now: Time.utc(2020))))
    end

    def historical_formula(resource_version)
      formula("requests") do
        T.bind(self, T.class_of(Formula))
        url "https://github.com/psf/requests/archive/refs/tags/v2.29.0.tar.gz"
        if resource_version
          resource "certifi" do
            url "https://files.pythonhosted.org/packages/11/22/33/certifi-#{resource_version}.tar.gz"
          end
        end
      end
    end

    def stub_historical_resource
      allow(matcher).to receive(:reconcile_history).and_call_original
      allow(Homebrew::Vulns::OSV).to receive(:query_batch) do |packages|
        packages.map do |pkg|
          next [] if pkg[:name] != "certifi"

          [{ "id" => "CVE-2024-1234" }]
        end
      end
      allow(Homebrew::Vulns::OSV).to receive(:vulnerability).with("CVE-2024-1234")
                                                            .and_return(resource_data)
      allow(FormulaVersions).to receive(:new).and_return(versions)
      allow(versions).to receive(:rev_list) { |_, &block| block.call("old", "Formula/r/requests.rb") }
      allow(versions).to receive(:formula_at_revision) { |_, _, &block| block.call(old_formula) }
      allow(Utils).to receive(:popen_read).with(
        "git", "-C", anything, "diff-tree", "--root", "--no-commit-id", "--name-only",
        "--find-renames", "--diff-filter=AR", "-r", "old", safe: true
      ).and_return("Formula/r/requests.rb\n")
    end

    context "when a stored resource is no longer in the formula" do
      let(:stored) { stored_resource_record }

      before { stub_historical_resource }

      it "reconciles the historical interval even with no current hits" do
        reconcile_record do |path, _|
          expect(JSON.parse(File.read(path)).dig("affected", 0, "ranges", 0, "events"))
            .to eq [{ "introduced" => "2.29.0" }, { "fixed" => "2.31.0" }]
        end
      end

      it "deletes the record when every historical resource version was fixed" do
        allow(versions).to receive(:formula_at_revision) { |_, _, &block| block.call(historical_formula("1.3")) }

        reconcile_record { |path, _| expect(File.exist?(path)).to be false }
      end

      it "holds the record when the stored resource never existed", :aggregate_failures do
        allow(versions).to receive(:formula_at_revision) { |_, _, &block| block.call(historical_formula(nil)) }

        expect { reconcile_record { |path, original| expect(File.read(path)).to eq original } }
          .to output(/resource_not_found: 1/).to_stdout
      end

      it "holds when fresh queries no longer return the stored advisory", :aggregate_failures do
        allow(Homebrew::Vulns::OSV).to receive(:query_batch) { |packages| packages.map { [] } }
        expect { reconcile_record { |path, original| expect(File.read(path)).to eq original } }
          .to output(/resource_not_rediscovered: 1/).to_stdout
      end

      it "keeps unsupported mixed provenance outside fallback discovery" do
        stored.fetch("database_specific").fetch("upstream_evidence").concat(reviewed_git_evidence)
        reconcile_record { |path, original| expect(File.read(path)).to eq original }
      end

      it "leaves generated patch records outside fallback discovery" do
        stored.fetch("database_specific")["source"] = "generated"
        stored.fetch("affected").fetch(0).fetch("ecosystem_specific")["fix"] = "patch"
        reconcile_record { |path, original| expect(File.read(path)).to eq original }
      end
    end

    context "when a stored resource is no longer in the formula with additional fresh upstream hits" do
      let(:stored) { stored_resource_record }

      before do
        stub_historical_resource

        allow(Homebrew::Vulns::OSV).to receive(:query_batch) do |packages|
          packages.map do |pkg|
            if pkg[:name] == "certifi"
              [{ "id" => "CVE-2024-1234" }, { "id" => "CVE-2024-9999" }]
            else
              []
            end
          end
        end
      end

      it "does not create records" do
        allow(Homebrew::Vulns::OSV).to receive(:vulnerability)
          .with("CVE-2024-9999")
          .and_return(resource_data.merge("id" => "CVE-2024-9999", "aliases" => []))
        reconcile_record { |path, _| expect(Dir.glob(File.join(File.dirname(path), "BREW-*.json"))).to eq [path] }
      end
    end

    context "when a stored resource is no longer in the formula with a resource missing on one platform" do
      let(:stored) { stored_resource_record }

      before do
        stub_historical_resource

        linux_formula = formula("requests", url: "https://github.com/psf/requests/archive/refs/tags/v2.29.0.tar.gz")
        allow(versions).to receive(:formula_at_revision) do |_, _, &block|
          block.call(Homebrew::SimulateSystem.simulating_or_running_on_linux? ? linux_formula : old_formula)
        end
      end

      it "holds the formula", :aggregate_failures do
        expect { reconcile_record { |path, original| expect(File.read(path)).to eq original } }
          .to output(/resource_not_found: 1/).to_stdout
      end
    end

    context "when a stored resource is no longer in the formula with a preservation override" do
      let(:stored) { stored_resource_record }

      before do
        stub_historical_resource

        overrides = Homebrew::Vulns::AdvisoryOverrides.new({ "requests" => { "advisories" => {
          "GHSA-certifi" => { "preserve_homebrew_ranges" => true },
        } } })
        allow(matcher).to receive(:preserve_homebrew_ranges?) do |name, ids|
          overrides.preserve_homebrew_ranges?(name, ids)
        end
      end

      it "honours it before supplemental queries or history", :aggregate_failures do
        expect(matcher).not_to receive(:reconcile_history)
        expect(Homebrew::Vulns::OSV).not_to receive(:query_batch)
          .with([{ ecosystem: "PyPI", name: "certifi", version: nil }])
        reconcile_record { |path, original| expect(File.read(path)).to eq original }
      end
    end

    context "when a stored resource is no longer in the formula with a stored removed-resource record" do
      subject(:stored) { stored_resource_record }

      let(:dir) { mktmpdir.to_s }

      let(:path) { File.join(dir, "#{stored.fetch("id")}.json") }

      let(:original) { JSON.generate(stored) }

      before do
        stub_historical_resource

        stored
        allow(Homebrew::Vulns::Match).to receive(:new).and_call_original

        path

        File.write(path, original)
      end

      it "honours a skipped formula", :aggregate_failures do
        overrides = File.join(dir, "overrides.yml")
        File.write(overrides, "requests:\n  skip: true\n")
        expect(Homebrew::Vulns::OSV).not_to receive(:query_batch)
        cmd_for("requests", "--output", dir, "--overrides", overrides, "--reconcile-history").run
        expect(File.read(path)).to eq original
      end
    end

    context "when a stored resource is no longer in the formula with a failed supplemental resource query" do
      let(:stored) { stored_resource_record }

      before do
        stub_historical_resource

        allow(Homebrew::Vulns::OSV).to receive(:query_batch) do |packages|
          raise Homebrew::Vulns::OSV::Error, "unavailable" if packages.any? { |pkg| pkg[:name] == "certifi" }

          packages.map { [] }
        end
      end

      it "holds the formula", :aggregate_failures do
        expect { reconcile_record { |path, original| expect(File.read(path)).to eq original } }
          .to output(/upstream_unavailable: 1/).to_stdout
      end
    end

    it "requires an explicit overrides file" do
      expect { cmd_for("requests", "--output", "/unused", "--reconcile-history").run }
        .to raise_error(UsageError, /explicit.*--overrides/)
    end

    it "reports distinct failed revisions separately from platform loads and held records" do
      failures = [:arm, :intel].map do |arch|
        Homebrew::Vulns::History::LoadFailure.new(
          formula: "requests", revision: "abc123", path: "Formula/r/requests.rb",
          platform: "linux/#{arch}", error_class: "NoMethodError", message: "missing DSL"
        )
      end
      allow(matcher).to receive(:history_load_failures).and_return(failures)
      command = cmd_for("--verbose")

      expect { command.report_history_load_failures(matcher) }.to output(
        "  History loads: 1 failed formula revisions across 1 formulae (2 platform loads)\n    " \
        "requests: abc123:Formula/r/requests.rb [linux/arm] NoMethodError: missing DSL\n    " \
        "requests: abc123:Formula/r/requests.rb [linux/intel] NoMethodError: missing DSL\n",
      ).to_stdout
    end

    it "keeps failed-load details out of non-verbose summaries" do
      allow(matcher).to receive(:history_load_failures).and_return([
        Homebrew::Vulns::History::LoadFailure.new(
          formula: "requests", revision: "abc123", path: "Formula/r/requests.rb",
          platform: "linux/arm", error_class: "NoMethodError", message: "missing DSL"
        ),
      ])

      expect { cmd_for.report_history_load_failures(matcher) }
        .to output("  History loads: 1 failed formula revisions across 1 formulae (1 platform loads)\n").to_stdout
    end

    context "with a CPAN resource" do
      subject(:perl) do
        formula("perl-example", url: "https://cpan.metacpan.org/authors/id/X/XY/XYZ/Example-2.0.tar.gz")
      end

      let(:dir) { mktmpdir.to_s }

      let(:path) do
        allow(Homebrew::Vulns::OSV).to receive(:query_batch).and_return([[]])
        allow(Homebrew::Vulns::OSV).to receive(:vulnerability).and_raise(Homebrew::Vulns::OSV::NotFoundError, "404")
        allow(Formulary).to receive(:from_path).with(perl.path).and_return(perl)
        hit = matcher.advisories_for(perl).fetch(0)
        record = matcher.to_brew_record(perl, hit, now: Time.utc(2020))
        allow(matcher).to receive(:reconcile_history).and_return(result.with(state: :never_affected))
        write_test_file(Pathname(dir)/"#{record.fetch(:id)}.json", JSON.generate(record))
      end

      let(:overrides) { write_test_file(Pathname(dir)/"overrides.yml", "{}\n").to_s }

      before do
        allow(Homebrew::Vulns::CPANSec).to receive(:load).and_return(
          Homebrew::Vulns::CPANSec.new({ "meta" => {}, "dists" => {
            "Example" => { "advisories" => [{ "id" => "CPANSA-Example-1", "cves" => ["CVE-2022-4988"],
              "affected_versions" => ["<1.0"], "fixed_versions" => [">=1.0"] }] },
          } }),
        )

        path
      end

      it "reconciles a CPANSA fallback without an upstream hold after a supplemental 404", :aggregate_failures do
        expect do
          cmd_for("perl-example", "--output", dir, "--overrides", overrides,
                  "--reconcile-history", formulae: [perl]).run
        end.to output(/Reconciliation: 1 deleted; 0 matched records not revisited\n\z/).to_stdout
        expect([path.exist?, Homebrew.failed?]).to eq [false, false]
      end
    end

    context "with a preservation override" do
      subject(:original) { JSON.generate(stored) }

      let(:dir) { mktmpdir.to_s }

      let(:path) { File.join(dir, "#{stored.fetch("id")}.json") }

      before do
        stored
        allow(Homebrew::Vulns::Match).to receive(:new).and_call_original

        File.write(path, original)
      end

      it "loads the override before any history walk", :aggregate_failures do
        overrides = File.join(dir, "overrides.yml")
        File.write(overrides, "requests:\n  advisories:\n    CVE-2024-1234:\n      preserve_homebrew_ranges: true\n")
        expect { cmd_for("requests", "--output", dir, "--overrides", overrides, "--reconcile-history").run }
          .to output(/0 history walks.*preserved: 1/m).to_stdout
        expect(File.read(path)).to eq original
      end
    end

    context "with distinct platform views" do
      let(:walked) { [] }

      before do
        allow(Formulary).to receive(:from_path).with(requests.path) do
          Formulary.from_contents("requests", requests.path, <<~RUBY)
            class Requests < Formula
              url "https://files.pythonhosted.org/packages/aa/bb/cc/requests-2.31.0.tar.gz"
              head "https://github.com/psf/requests.git"
            end
          RUBY
        end
        allow(matcher).to receive(:reconcile_history) do |view, _hit|
          walked << [Homebrew::SimulateSystem.current_os, Homebrew::SimulateSystem.current_arch, view.object_id]
          result
        end
      end

      it "loads and walks each platform's formula view" do
        reconcile_record do |_path, _original|
          expect([walked.map(&:last).uniq.length, walked.map { |os, arch, _| [os == :linux, arch] }]).to eq(
            [4, [[false, :arm], [false, :intel], [true, :arm], [true, :intel]]],
          )
        end
      end
    end

    context "with a partially matched record and a failed upstream fetch" do
      before do
        stored
        allow(Homebrew::Vulns::Match).to receive(:new).and_call_original
        allow(Homebrew::Vulns::OSV).to receive(:vulnerability).and_raise(Homebrew::Vulns::OSV::ApiError,
                                                                         "unavailable")
      end

      it "holds the record instead of deleting it", :aggregate_failures do
        expect do
          reconcile_record { |path, original| expect([File.read(path), Homebrew.failed?]).to eq [original, false] }
        end
          .to output(/upstream_unavailable: 1/).to_stdout
      end
    end

    context "when a later platform cannot fetch upstream records" do
      before do
        stored
        allow(matcher).to receive(:advisories_for).and_raise(Homebrew::Vulns::OSV::ApiError, "503")
      end

      it "holds the formula", :aggregate_failures do
        expect do
          reconcile_record { |path, original| expect([File.read(path), Homebrew.failed?]).to eq [original, false] }
        end
          .to output(/upstream_unavailable: 1/).to_stdout
      end
    end

    it "writes split history without covering the unaffected gap" do
      intervals = [
        Homebrew::Vulns::Match::Interval.new(introduced: "2.20.0", fixed: "2.21.0"),
        Homebrew::Vulns::Match::Interval.new(introduced: "2.27.0", fixed: "2.28.1"),
      ]
      allow(matcher).to receive(:reconcile_history).and_return(result.with(intervals: intervals.map(&:serialize)))

      reconcile_record do |path, _original|
        expect(JSON.parse(File.read(path)).dig("affected", 0, "ranges", 0, "events")).to eq [
          { "introduced" => "2.20.0" }, { "fixed" => "2.21.0" },
          { "introduced" => "2.27.0" }, { "fixed" => "2.28.1" }
        ]
      end
    end

    it "does not fill a reviewed unaffected gap during reconciliation", :aggregate_failures do
      stored.fetch("affected").fetch(0).fetch("ranges").fetch(0)["events"] = [
        { "introduced" => "0" }, { "fixed" => "2.21.0" },
        { "introduced" => "2.27.0" }, { "fixed" => "2.31.0" }
      ]

      expect { reconcile_record { |path, original| expect(File.read(path)).to eq original } }
        .to output(/range_expansion: 1/).to_stdout
    end

    it "preserves an identical reviewed split history byte for byte" do
      intervals = [
        Homebrew::Vulns::Match::Interval.new(introduced: "2.20.0", fixed: "2.21.0"),
        Homebrew::Vulns::Match::Interval.new(introduced: "2.27.0", fixed: "2.28.1"),
      ]
      stored.fetch("affected").fetch(0)["ranges"] = intervals.map do |interval|
        { "type" => "ECOSYSTEM", "events" => JSON.parse(JSON.generate(interval.events)) }
      end
      allow(matcher).to receive(:reconcile_history).and_return(result.with(intervals: intervals.map(&:serialize)))

      reconcile_record { |path, original| expect(File.read(path)).to eq original }
    end

    it "keeps unknown platforms held even when another platform is affected", :aggregate_failures do
      allow(matcher).to receive(:reconcile_history) do
        if Homebrew::SimulateSystem.simulating_or_running_on_linux?
          history_result(state: :unresolved, reasons: [:history_unavailable])
        else
          result
        end
      end

      expect { reconcile_record { |path, original| expect(File.read(path)).to eq original } }
        .to output(/history_unavailable: 1/).to_stdout
    end

    it "counts held records only in the reconciliation summary" do
      allow(matcher).to receive(:reconcile_history)
        .and_return(history_result(state: :unresolved, reasons: [:history_unavailable]))

      expect { reconcile_record { nil } }
        .to output(/ history walks, 0 range-basis skips\)\n  Reconciliation:.*history_unavailable: 1/m).to_stdout
    end

    it "does not delete a record affected on only one platform" do
      allow(matcher).to receive(:reconcile_history) do
        Homebrew::SimulateSystem.simulating_or_running_on_linux? ? result : result.with(state: :never_affected)
      end

      reconcile_record do |path, _original|
        expect(JSON.parse(File.read(path)).dig("affected", 0, "ranges", 0, "events")).to eq [
          { "introduced" => "2.20.0" }, { "fixed" => "2.28.1" }
        ]
      end
    end

    it "shrinks a matched terminal range while preserving every other field" do
      reconcile_record do |path, _original|
        updated = JSON.parse(File.read(path))
        expected = stored.deep_dup
        expected["modified"] = updated.fetch("modified")
        expected.fetch("affected").fetch(0)["ranges"] = [{ "type" => "ECOSYSTEM", "events" => [
          { "introduced" => "2.20.0" }, { "fixed" => "2.28.1" }
        ] }]
        expect(updated).to eq expected
      end
    end

    it "deletes a matched record only after all platforms prove it was never affected" do
      allow(matcher).to receive(:reconcile_history).and_return(result.with(state: :never_affected))
      reconcile_record { |path, _| expect(File).not_to exist(path) }
    end

    def reconcile_again(path, now: nil)
      allow(Time).to receive(:now).and_return(now) if now
      dir = File.dirname(path)
      cmd_for("requests", "--output", dir, "--overrides", File.join(dir, "overrides.yml"), "--reconcile-history").run
    end

    context "with a previously corrected record" do
      before { allow(Time).to receive(:now).and_return(Time.utc(2025)) }

      it "leaves a corrected record byte-identical on a later reconciliation", :aggregate_failures do
        reconcile_record do |path, _original|
          corrected = File.read(path)
          expect { reconcile_again(path, now: Time.utc(2026)) }.to output(/0 records written.*1 unchanged/).to_stdout
          expect(File.read(path)).to eq corrected
        end
      end
    end

    context "with a deleted record" do
      before { allow(matcher).to receive(:reconcile_history).and_return(result.with(state: :never_affected)) }

      it "does not recreate a deleted record on a later reconciliation", :aggregate_failures do
        reconcile_record do |path, _original|
          expect(matcher).not_to receive(:reconcile_history)
          reconcile_again(path)
          expect(File).not_to exist(path)
        end
      end
    end

    it "does not reconcile a generated record", :aggregate_failures do
      stored.fetch("database_specific")["source"] = "generated"
      expect(matcher).not_to receive(:reconcile_history)
      reconcile_record { |path, original| expect(File.read(path)).to eq original }
    end

    it "does not reconcile a patch fix even if its source is matched", :aggregate_failures do
      stored.fetch("affected").fetch(0).fetch("ecosystem_specific")["fix"] = "patch"
      expect(matcher).not_to receive(:reconcile_history)
      reconcile_record { |path, original| expect(File.read(path)).to eq original }
    end

    it "leaves a preserved record byte-identical" do
      allow(matcher).to receive(:reconcile_history).and_return(result.with(state: :preserved))
      reconcile_record { |path, original| expect(File.read(path)).to eq original }
    end

    it "leaves unresolved history byte-identical" do
      allow(matcher).to receive(:reconcile_history).and_return(result.with(state:   :unresolved,
                                                                           reasons: [:subject_changed]))
      reconcile_record { |path, original| expect(File.read(path)).to eq original }
    end

    it "leaves a disappeared current match unchanged" do
      stored
      allow(Homebrew::Vulns::OSV).to receive(:query_batch).and_return([[], []])
      reconcile_record { |path, original| expect(File.read(path)).to eq original }
    end

    it "does not create new records" do
      Dir.mktmpdir do |dir|
        overrides = File.join(dir, "overrides.yml")
        File.write(overrides, "{}\n")
        cmd_for("requests", "--output", dir, "--overrides", overrides, "--reconcile-history").run
        expect(Dir.glob(File.join(dir, "BREW-*.json"))).to be_empty
      end
    end

    it "rejects changed stored provenance before walking history", :aggregate_failures do
      stored.fetch("database_specific").fetch("upstream_evidence").fetch(0)["name"] = "another-package"
      expect(matcher).not_to receive(:reconcile_history)
      reconcile_record { |path, original| expect(File.read(path)).to eq original }
    end

    it "does not expand an existing affected interval" do
      allow(matcher).to receive(:reconcile_history).and_return(
        result.with(intervals: [result.intervals.fetch(0).with(fixed: "2.32.0").serialize]),
      )
      reconcile_record { |path, original| expect(File.read(path)).to eq original }
    end

    it "classifies an open reconciliation result as reopened", :aggregate_failures do
      allow(matcher).to receive(:reconcile_history).and_return(
        result.with(intervals: [result.intervals.fetch(0).with(fixed: nil).serialize]),
      )
      expect { reconcile_record { |path, original| expect(File.read(path)).to eq original } }
        .to output(/reopened: 1/).to_stdout
    end

    it "distinguishes an invalid interval from range expansion", :aggregate_failures do
      allow(matcher).to receive(:reconcile_history).and_return(
        result.with(intervals: [result.intervals.fetch(0).with(introduced: "2.28.1").serialize]),
      )
      expect { reconcile_record { |path, original| expect(File.read(path)).to eq original } }
        .to output(/invalid_interval: 1/).to_stdout
    end

    it "reports a generated alias as protected", :aggregate_failures do
      stored.fetch("database_specific")["source"] = "generated"
      expect { reconcile_record { |path, original| expect(File.read(path)).to eq original } }
        .to output(/alias_protected: 1/).to_stdout
    end

    it "does not replace multiple intervals", :aggregate_failures do
      stored.fetch("affected").fetch(0).fetch("ranges").fetch(0).fetch("events") << { "introduced" => "2.32.0" }
      expect(matcher).not_to receive(:reconcile_history)
      reconcile_record { |path, original| expect(File.read(path)).to eq original }
    end

    it "unions differing known platform histories" do
      allow(matcher).to receive(:reconcile_history) do
        Homebrew::Vulns::Match::ReconciledHistory.new(
          state:     :range,
          intervals: [Homebrew::Vulns::Match::Interval.new(
            introduced: "2.20.0",
            fixed:      Homebrew::SimulateSystem.simulating_or_running_on_linux? ? "2.29.0" : "2.28.1",
          )],
          reasons:   [],
        )
      end
      reconcile_record do |path, _original|
        expect(JSON.parse(File.read(path)).dig("affected", 0, "ranges", 0, "events")).to eq [
          { "introduced" => "2.20.0" }, { "fixed" => "2.29.0" }
        ]
      end
    end

    it "unions disjoint platform intervals without filling their safe gap" do
      allow(matcher).to receive(:reconcile_history) do
        if Homebrew::SimulateSystem.simulating_or_running_on_linux?
          history_result(introduced: "2.27.0", fixed: "2.28.1")
        else
          history_result(introduced: "2.20.0", fixed: "2.21.0")
        end
      end

      reconcile_record do |path, _original|
        expect(JSON.parse(File.read(path)).dig("affected", 0, "ranges", 0, "events")).to eq [
          { "introduced" => "2.20.0" }, { "fixed" => "2.21.0" },
          { "introduced" => "2.27.0" }, { "fixed" => "2.28.1" }
        ]
      end
    end

    it "unions overlapping platform intervals before narrowing the reviewed range" do
      allow(matcher).to receive(:reconcile_history) do
        if Homebrew::SimulateSystem.simulating_or_running_on_linux?
          history_result(introduced: "2.26.0", fixed: "2.28.1")
        else
          history_result(introduced: "2.20.0", fixed: "2.27.0")
        end
      end

      reconcile_record do |path, _original|
        expect(JSON.parse(File.read(path)).dig("affected", 0, "ranges", 0, "events")).to eq [
          { "introduced" => "2.20.0" }, { "fixed" => "2.28.1" }
        ]
      end
    end

    it "holds a match missing from an alternate platform" do
      stored
      allow(Homebrew::Vulns::OSV).to receive(:query_batch) do
        Homebrew::SimulateSystem.simulating_or_running_on_linux? ? [[], []] : [[{ "id" => "CVE-2024-1234" }], []]
      end
      reconcile_record { |path, original| expect(File.read(path)).to eq original }
    end

    context "when the stored record is not a JSON object" do
      let(:dir) { mktmpdir.to_s }

      let(:path) { File.join(dir, "#{stored.fetch("id")}.json") }

      let(:command) do
        overrides = File.join(dir, "overrides.yml")
        File.write(overrides, "{}\n")
        cmd_for("requests", "--output", dir, "--overrides", overrides, "--reconcile-history")
      end

      it "holds a record that becomes malformed during the history walk", :aggregate_failures do
        File.write(path, JSON.generate(stored))
        allow(matcher).to receive(:reconcile_history) do
          File.write(path, "{")
          result
        end

        expect { command.run }.to output(/record_changed: 1/).to_stdout
        expect(File.read(path)).to eq "{"
      end

      it "stops reconciling the formula when the record is a JSON array", :aggregate_failures do
        File.write(path, "[]\n")
        expect(matcher).not_to receive(:reconcile_history)

        expect { command.run }
          .to output("Error: #{stored.fetch("id")}: invalid alias #{path}; leaving family unchanged\n").to_stderr
        expect(Homebrew).to have_failed
      end
    end

    it "does not reconcile a range result without intervals", :aggregate_failures do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "#{stored.fetch("id")}.json")
        original = JSON.generate(stored)
        File.write(path, original)
        emitter = Homebrew::DevCmd::AdvisoryMatch::DirEmitter.new(dir, verbose: true, close_open_ranges: true)
        record = matcher.to_brew_record(requests, matcher.advisories_for(requests).fetch(0))

        expect { emitter.reconcile(record, result.with(intervals: [])) }
          .to output("Warning: #{stored.fetch("id")}: invalid_interval; leaving it unchanged\n").to_stderr
        expect(File.read(path)).to eq original
      end
    end

    context "when the current formula still matches a stored resource record's advisory" do
      let(:stored) { stored_resource_record }

      it "does not query the stored resource again", :aggregate_failures do
        expect(matcher).to receive(:resource_advisories_for).with([], formula_name: "requests").and_call_original

        expect { reconcile_record { |path, original| expect(File.read(path)).to eq original } }
          .to output(/provenance_changed: 1/).to_stdout
      end
    end

    context "when the record changes during the history walk" do
      subject(:edited) { stored.merge("summary" => "Reviewed concurrently") }

      let(:dir) { mktmpdir.to_s }

      let(:path) { File.join(dir, "#{stored.fetch("id")}.json") }

      before do
        File.write(path, JSON.generate(stored))
        overrides = File.join(dir, "overrides.yml")
        File.write(overrides, "{}\n")

        allow(matcher).to receive(:reconcile_history) do
          File.write(path, JSON.generate(edited))
          result
        end
        cmd_for("requests", "--output", dir, "--overrides", overrides, "--reconcile-history").run
      end

      it "preserves the concurrent edit" do
        expect(JSON.parse(File.read(path))).to eq edited
      end
    end
  end

  context "without creating a canonical duplicate" do
    let(:dir) { mktmpdir.to_s }

    let(:alias_path) { File.join(dir, "BREW-requests-GHSA-old.json") }

    before do
      stub_osv_hit("GHSA-old", aliases: ["CVE-2024-1234"], fixed: "2.28.1")

      File.write(alias_path, JSON.generate({
        "id"                => "BREW-requests-GHSA-old",
        "summary"           => "stale",
        "upstream"          => ["GHSA-old"],
        "affected"          => [{
          "package"            => { "ecosystem" => "Homebrew", "name" => "requests" },
          "ranges"             => [{ "type" => "ECOSYSTEM", "events" => [
            { "introduced" => "0" }, { "fixed" => "2.28.1" }
          ] }],
          "ecosystem_specific" => { "upstream_fixed_in" => "2.28.1" },
        }],
        "database_specific" => {
          "source"            => "matched",
          "upstream_evidence" => reviewed_git_evidence,
        },
      }))

      cmd_for("requests", "--output", dir, "--no-history").run
    end

    it "updates one existing matched alias" do
      files = Dir.glob(File.join(dir, "*.json"))
      refreshed = JSON.parse(File.read(alias_path))
      expect([files, refreshed.values_at("id", "summary", "upstream")]).to eq [
        [alias_path],
        ["BREW-requests-GHSA-old", "s", ["GHSA-old", "CVE-2024-1234"]],
      ]
    end
  end

  context "with multiple records for an alias family" do
    let(:dir) { mktmpdir.to_s }

    let!(:originals) do
      stub_osv_hit("GHSA-old", aliases: ["CVE-2024-1234"], fixed: "2.28.1")
      ["GHSA-old", "PYSEC-old"].to_h do |id|
        path = File.join(dir, "BREW-requests-#{id}.json")
        record = {
          "id"                => "BREW-requests-#{id}",
          "summary"           => id,
          "upstream"          => [id, "GHSA-old"],
          "affected"          => [{
            "package" => { "ecosystem" => "Homebrew", "name" => "requests" },
            "ranges"  => [{ "type" => "ECOSYSTEM", "events" => [
              { "introduced" => "0" }, { "fixed" => "2.28.1" }
            ] }],
          }],
          "database_specific" => { "source" => "matched" },
        }
        File.write(path, JSON.generate(record))
        [path, record]
      end
    end

    it "leaves the original records unchanged", :aggregate_failures do
      expect { cmd_for("requests", "--output", dir, "--no-history").run }
        .to output(/multiple alias records/).to_stderr
      actual = originals.to_h { |path, _| [path, JSON.parse(File.read(path))] }
      expect([actual, Homebrew.failed?]).to eq [originals, true]
    end
  end

  context "with a terminal alias" do
    let(:matcher) { Homebrew::Vulns::Match.new }

    let(:dir) { mktmpdir.to_s }

    let(:alias_path) { File.join(dir, "BREW-requests-GHSA-old.json") }

    before do
      stub_osv_hit("GHSA-old", aliases: ["CVE-2024-1234"], fixed: "2.32.0")
      allow(Homebrew::Vulns::Match).to receive(:new).and_return(matcher)
      File.write(alias_path, JSON.generate({
        "id"                => "BREW-requests-GHSA-old",
        "upstream"          => ["GHSA-old"],
        "affected"          => [{
          "package"            => { "ecosystem" => "Homebrew", "name" => "requests" },
          "ranges"             => [{ "type" => "ECOSYSTEM", "events" => [
            { "introduced" => "0" }, { "fixed" => "2.30.0" }
          ] }],
          "ecosystem_specific" => { "upstream_fixed_in" => "2.32.0" },
        }],
        "database_specific" => {
          "source"            => "matched",
          "upstream_evidence" => reviewed_git_evidence,
        },
      }))
    end

    it "uses a terminal alias to decide whether reintroduction history is required", :aggregate_failures do
      expect(matcher).to receive(:first_reintroduced_version).and_return("2.31.0")
      expect { cmd_for("requests", "--output", dir, "--new-history").run }.to output(/1 history walks/).to_stdout
      expect(JSON.parse(File.read(alias_path)).dig("affected", 0, "ranges", 0, "events")).to eq([
        { "introduced" => "0" }, { "fixed" => "2.30.0" }, { "introduced" => "2.31.0" }
      ])
    end
  end

  context "without emitting a matched duplicate" do
    let(:dir) { mktmpdir.to_s }

    let(:generated_path) { File.join(dir, "BREW-requests-GHSA-old.json") }

    before { stub_osv_hit("GHSA-old", aliases: ["CVE-2024-1234"], fixed: "2.28.1") }

    it "protects a generated alias", :aggregate_failures do
      generated = {
        "id"                => "BREW-requests-GHSA-old",
        "upstream"          => ["GHSA-old"],
        "affected"          => [{
          "package"            => { "ecosystem" => "Homebrew", "name" => "requests" },
          "ecosystem_specific" => { "fix" => "patch" },
        }],
        "database_specific" => { "source" => "generated" },
      }
      File.write(generated_path, JSON.generate(generated))

      expect { cmd_for("requests", "--output", dir, "--no-history").run }
        .to output(/1 generated left as-is/).to_stdout
      expect([
        JSON.parse(File.read(generated_path)),
        File.exist?(File.join(dir, "BREW-requests-CVE-2024-1234.json")),
      ]).to eq [generated, false]
    end
  end

  context "with overlapping alias groups" do
    let(:dir) { mktmpdir.to_s }

    before do
      shared_path = File.join(dir, "BREW-requests-GHSA-shared.json")
      File.write(shared_path, JSON.generate({
        "id"                => "BREW-requests-GHSA-shared",
        "upstream"          => ["GHSA-shared"],
        "affected"          => [{
          "package" => { "ecosystem" => "Homebrew", "name" => "requests" },
          "ranges"  => [{ "type" => "ECOSYSTEM", "events" => [{ "introduced" => "0" }] }],
        }],
        "database_specific" => { "source" => "matched" },
      }))
    end

    it "rejects the groups before writing either family", :aggregate_failures do
      emitter = Homebrew::DevCmd::AdvisoryMatch::DirEmitter.new(dir, verbose: false, close_open_ranges: false)

      errors = emitter.prepare_aliases("requests", {
        "BREW-requests-CVE-one" => ["BREW-requests-CVE-one", "BREW-requests-GHSA-shared"],
        "BREW-requests-CVE-two" => ["BREW-requests-CVE-two", "BREW-requests-GHSA-shared"],
      })

      expect(errors.join("\n")).to include("identity also belongs")
      expect(File).not_to exist(File.join(dir, "BREW-requests-CVE-one.json"))
      expect(File).not_to exist(File.join(dir, "BREW-requests-CVE-two.json"))
    end
  end

  context "when an alias filename and record id disagree" do
    let(:dir) { mktmpdir.to_s }

    let(:alias_path) { File.join(dir, "BREW-requests-GHSA-old.json") }

    let(:conflicting) do
      {
        "id"                => "BREW-requests-GHSA-other",
        "upstream"          => ["GHSA-old"],
        "affected"          => [{
          "package" => { "ecosystem" => "Homebrew", "name" => "requests" },
          "ranges"  => [{ "type" => "ECOSYSTEM", "events" => [{ "introduced" => "0" }] }],
        }],
        "database_specific" => { "source" => "matched" },
      }
    end

    before do
      stub_osv_hit("GHSA-old", aliases: ["CVE-2024-1234"], fixed: "2.28.1")

      File.write(alias_path, JSON.generate(conflicting))
    end

    it "fails closed", :aggregate_failures do
      expect { cmd_for("requests", "--output", dir, "--no-history").run }.to output(/mismatched id/).to_stderr
      expect(JSON.parse(File.read(alias_path))).to eq conflicting
      expect(File).not_to exist(File.join(dir, "BREW-requests-CVE-2024-1234.json"))
      expect(Homebrew.failed?).to be true
    end
  end

  context "when an alias database_specific value is not an object" do
    let(:dir) { mktmpdir.to_s }

    let(:alias_path) { File.join(dir, "BREW-requests-GHSA-old.json") }

    let(:existing) do
      {
        "id"                => "BREW-requests-GHSA-old",
        "upstream"          => ["GHSA-old", "CVE-2024-1234"],
        "affected"          => [{
          "package" => { "ecosystem" => "Homebrew", "name" => "requests" },
          "ranges"  => [{ "type" => "ECOSYSTEM", "events" => [{ "introduced" => "0" }] }],
        }],
        "database_specific" => "bad",
      }
    end

    before do
      stub_osv_hit("GHSA-old", aliases: ["CVE-2024-1234"], fixed: "2.28.1")

      File.write(alias_path, JSON.generate(existing))
    end

    it "fails closed", :aggregate_failures do
      expect { cmd_for("requests", "--output", dir, "--no-history").run }.to output(/unsupported source/).to_stderr
      expect(JSON.parse(File.read(alias_path))).to eq existing
      expect(File).not_to exist(File.join(dir, "BREW-requests-CVE-2024-1234.json"))
      expect(Homebrew.failed?).to be true
    end
  end

  context "when an alias package value is not an object" do
    let(:dir) { mktmpdir.to_s }

    let(:alias_path) { File.join(dir, "BREW-requests-GHSA-old.json") }

    let(:existing) do
      {
        "id"                => "BREW-requests-GHSA-old",
        "upstream"          => ["GHSA-old", "CVE-2024-1234"],
        "affected"          => [{
          "package" => "bad",
          "ranges"  => [{ "type" => "ECOSYSTEM", "events" => [{ "introduced" => "0" }] }],
        }],
        "database_specific" => { "source" => "matched" },
      }
    end

    before do
      stub_osv_hit("GHSA-old", aliases: ["CVE-2024-1234"], fixed: "2.28.1")

      File.write(alias_path, JSON.generate(existing))
    end

    it "fails closed", :aggregate_failures do
      expect { cmd_for("requests", "--output", dir, "--no-history").run }
        .to output(/unsupported affected entries/).to_stderr
      expect(JSON.parse(File.read(alias_path))).to eq existing
      expect(File).not_to exist(File.join(dir, "BREW-requests-CVE-2024-1234.json"))
      expect(Homebrew.failed?).to be true
    end
  end

  context "when an alias has multiple affected entries" do
    let(:dir) { mktmpdir.to_s }

    let(:alias_path) { File.join(dir, "BREW-requests-GHSA-old.json") }

    let(:existing) do
      {
        "id"                => "BREW-requests-GHSA-old",
        "upstream"          => ["GHSA-old", "CVE-2024-1234"],
        "affected"          => [
          {
            "package" => { "ecosystem" => "Homebrew", "name" => "requests" },
            "ranges"  => [{ "type" => "ECOSYSTEM", "events" => [
              { "introduced" => "0" }, { "fixed" => "2.27.0" }
            ] }],
          },
          {
            "package" => { "ecosystem" => "Homebrew", "name" => "requests" },
            "ranges"  => [{ "type" => "ECOSYSTEM", "events" => [
              { "introduced" => "2.27.1" }, { "fixed" => "2.28.0" }
            ] }],
          },
        ],
        "database_specific" => { "source" => "matched" },
      }
    end

    before do
      stub_osv_hit("GHSA-old", aliases: ["CVE-2024-1234"], fixed: "2.28.1")

      File.write(alias_path, JSON.generate(existing))
    end

    it "fails closed", :aggregate_failures do
      expect { cmd_for("requests", "--output", dir, "--no-history").run }
        .to output(/unsupported affected entries/).to_stderr
      expect(JSON.parse(File.read(alias_path))).to eq existing
      expect(File).not_to exist(File.join(dir, "BREW-requests-CVE-2024-1234.json"))
      expect(Homebrew.failed?).to be true
    end
  end

  context "with matched records in the output directory" do
    let(:dir) { mktmpdir.to_s }

    let(:path) { File.join(dir, "BREW-requests-CVE-2024-1234.json") }

    let(:record) { JSON.parse(File.read(path)) }

    before { stub_osv_hit("CVE-2024-1234", fixed: "2.28.1") }

    it "reports writes and unchanged records", :aggregate_failures do
      expect { cmd_for("requests", "--output", dir, "--no-history").run }.to output(/1 records written/).to_stdout

      # A second run with the same output should report 0 written / 1 unchanged.
      expect { cmd_for("requests", "--output", dir, "--no-history").run }
        .to output(/0 records written to #{Regexp.escape(dir)} \(1 unchanged, 0 generated/).to_stdout
    end

    it "writes the affected package and range", :aggregate_failures do
      cmd_for("requests", "--output", dir, "--no-history").run
      expect(record.dig("affected", 0, "package"))
        .to eq("ecosystem" => "Homebrew", "name" => "requests", "purl" => "pkg:brew/requests")
      expect(record.dig("affected", 0, "ranges", 0, "events", 1)).to eq("fixed" => requests.pkg_version.to_s)
    end

    it "records the source and strategy", :aggregate_failures do
      cmd_for("requests", "--output", dir, "--no-history").run
      expect(record.dig("database_specific", "source")).to eq "matched"
      expect(record.dig("database_specific", "strategy")).to eq "git"
    end
  end

  describe "range basis identities" do
    let(:dir) { Dir.mktmpdir }
    let(:emitter) { Homebrew::DevCmd::AdvisoryMatch::DirEmitter.new(dir, verbose: false, close_open_ranges: true) }

    after { FileUtils.remove_entry(dir) }

    def basis_for(evidence, ecosystem_specific = {})
      emitter.range_basis({
        affected:          [{ ecosystem_specific: }],
        database_specific: { upstream_evidence: evidence },
      })
    end

    it "detects distro, CPANSA, Git, scoped package and checkability drift alongside registry evidence" do
      cases = [
        [{ strategy: :distro, key: "Debian:13/foo" }, { strategy: :distro, key: "Ubuntu:24.04/bar" }],
        [{ strategy: :cpansa, key: "pkg:cpan/Foo@1" }, { strategy: :cpansa, key: "pkg:cpan/Bar@1" }],
        [{ strategy: :git, key: "https://github.com/o/old" },
         { strategy: :git, key: "https://github.com/o/new" }],
        [{ strategy: :registry, key: "pkg:npm/@scope-a/name@1" },
         { strategy: :registry, key: "pkg:npm/@scope-b/other@1" }],
        [{ strategy: :registry, key: "pkg:pypi/x@1", subject_version: nil },
         { strategy: :registry, key: "pkg:pypi/x@1", subject_version: "1" }],
      ]
      outcomes = cases.map do |before, after|
        primary = { strategy: :registry, key: "pkg:pypi/primary@1" }

        basis_for([primary, before]) != basis_for([primary, after])
      end
      expect(outcomes).to eq [true, true, true, true, true]
    end

    it "detects removal of a secondary resource even when the deciding resource is unchanged" do
      deciding = { strategy: :registry, key: "pkg:pypi/x@1", resource: "first" }
      secondary = { strategy: :registry, key: "pkg:pypi/y@1", resource: "second" }
      eco = { resource_purl: "pkg:pypi/x@1" }

      expect(basis_for([deciding, secondary], eco)).not_to eq basis_for([deciding], eco)
    end

    it "retains the multiplicity of separate resources shipping the same package" do
      first = { strategy: :registry, key: "pkg:pypi/x@1", resource: "first" }
      second = { strategy: :registry, key: "pkg:pypi/x@2", resource: "second" }

      expect(basis_for([first, second])).not_to eq basis_for([first])
    end

    it "ignores evidence order, duplicate provenance, resource labels and package versions" do
      first = { strategy: :registry, key: "upstream:pkg:pypi/x@1", subject_version: "1" }
      second = { strategy: :cpansa, key: "pkg:cpan/Foo@1", subject_version: "1", resource: "old" }

      expect(basis_for([first, second, first])).to eq basis_for([
        second.merge(key: "pkg:cpan/Foo@2", subject_version: "2", resource: "new"),
        first.merge(key: "upstream:pkg:pypi/x@2", subject_version: "2"),
      ])
    end

    it "detects removal of an upstream fixed threshold" do
      expect(basis_for([], { upstream_fixed_in: "1" })).not_to eq basis_for([])
    end

    it "uses runtime identities across CPAN author transfers and equivalent PyPI spellings" do
      identities = [
        ["cpansa", "CPAN", "Foo", "pkg:cpan/ABCD/Foo@1.0", "pkg:cpan/EFGH/Foo@1.1"],
        ["registry", "PyPI", "foo-bar", "pkg:pypi/foo.bar@1.0", "pkg:pypi/foo-bar@1.1"],
      ]
      outcomes = identities.map do |strategy, ecosystem, name, previous_key, current_key|
        row = { strategy:, ecosystem:, name:, resource: "dependency", subject_version: "1.0" }
        basis_for([row.merge(key: previous_key)], { resource_purl: previous_key }) ==
          basis_for([row.merge(key: current_key)], { resource_purl: current_key })
      end

      expect(outcomes).to eq [true, true]
    end
  end

  describe "generated alias ownership" do
    let(:dir) { Dir.mktmpdir }

    let(:emitter) { Homebrew::DevCmd::AdvisoryMatch::DirEmitter.new(dir, verbose: false, close_open_ranges: true) }

    let(:outcomes) do
      cases = [["generated", "matched"], ["generated", "generated"], ["generated", "matched", "matched"]]
      cases.map do |sources|
        scenario_dir = mktmpdir.to_s
        owner = Homebrew::DevCmd::AdvisoryMatch::DirEmitter.new(scenario_dir, verbose: false, close_open_ranges: true)
        paths = sources.each_with_index.map do |source, index|
          write_test_file(Pathname(scenario_dir)/"BREW-requests-GHSA-#{index}.json", JSON.generate({
            id:                "BREW-requests-GHSA-#{index}",
            upstream:          ["CVE-2024-1234"],
            affected:          [{ package: { ecosystem: "Homebrew", name: "requests" } }],
            database_specific: { source: },
          })).to_s
        end
        originals = paths.map { |path| File.read(path) }
        errors = owner.prepare_aliases("requests", {
          "BREW-requests-CVE-2024-1234" => ["BREW-requests-CVE-2024-1234"],
        })

        [errors, owner.alias_protected?("BREW-requests-CVE-2024-1234"),
         owner.alias_target_paths("BREW-requests-CVE-2024-1234"), paths.map { |path| File.read(path) }] ==
          [[], true, [], originals]
      end
    end

    after { FileUtils.remove_entry(dir) }

    it "protects generated families with one or more generated or matched siblings" do
      expect(outcomes).to eq [true, true, true]
    end

    it "rejects a generated record affecting another formula before granting ownership" do
      File.write(File.join(dir, "BREW-requests-CVE-2024-1234.json"), JSON.generate({
        id:                "BREW-requests-CVE-2024-1234",
        affected:          [{ package: { ecosystem: "Homebrew", name: "another-formula" } }],
        database_specific: { source: "generated" },
      }))

      expect(emitter.prepare_aliases("requests", {
        "BREW-requests-CVE-2024-1234" => ["BREW-requests-CVE-2024-1234"],
      })).to include(/unsupported affected entries/)
    end
  end

  describe "range basis migration" do
    let(:dir) { Dir.mktmpdir }

    let(:existing) do
      {
        id:                "BREW-requests-CVE-2024-1234",
        affected:          [{
          package: { ecosystem: "Homebrew", name: "requests" },
          ranges:  [{ type: "ECOSYSTEM", events: [{ introduced: "0" }, { fixed: "2.28.1" }] }],
        }],
        database_specific: { source: "matched" },
      }
    end

    def path = File.join(dir, "BREW-requests-CVE-2024-1234.json")
    before { stub_osv_hit("CVE-2024-1234", fixed: "2.28.1") }
    after { FileUtils.remove_entry(dir) }

    context "for a legacy terminal record and adopts matching provenance" do
      before do
        File.write(path, JSON.generate(existing))
        matcher = Homebrew::Vulns::Match.new
        allow(matcher).to receive(:first_fixed_version).and_return("2.28.1")
        allow(Homebrew::Vulns::Match).to receive(:new).and_return(matcher)

        cmd_for("requests", "--output", dir, "--new-history").run
      end

      it "rechecks history" do
        refreshed = JSON.parse(File.read(path))
        expect([refreshed.dig("affected", 0, "ranges"),
                refreshed.dig("database_specific", "upstream_evidence")&.empty?])
          .to eq [JSON.parse(JSON.generate(existing.dig(:affected, 0, :ranges))), false]
      end
    end

    context "with missing, empty or invalid legacy ranges" do
      let(:cases) { [nil, [], [{ type: "ECOSYSTEM", events: [] }]] }

      let(:outcomes) do
        cases.map do |ranges|
          record = existing.deep_dup
          record[:affected].first[:ranges] = ranges
          File.write(path, JSON.generate(record))

          cmd_for("requests", "--output", dir, "--new-history").run

          JSON.parse(File.read(path)).dig("affected", 0, "ranges", 0, "events") ==
            [{ "introduced" => "2.27.0" }, { "fixed" => "2.28.1" }]
        end
      end

      before do
        matcher = Homebrew::Vulns::Match.new
        allow(matcher).to receive(:reconcile_history).and_return(history_result(introduced: "2.27.0"))
        allow(Homebrew::Vulns::Match).to receive(:new).and_return(matcher)
      end

      it "repairs the ranges after verifying history" do
        expect(outcomes).to eq [true, true, true]
      end
    end

    def stub_reconciled_history(result)
      stub_osv_hit("CVE-2024-1234", fixed: "2.32.0")
      matcher = Homebrew::Vulns::Match.new
      allow(matcher).to receive(:reconcile_history).and_return(result)
      allow(Homebrew::Vulns::Match).to receive(:new).and_return(matcher)
    end

    context "with changed provenance" do
      let(:outcomes) do
        [nil, [], [{ type: "ECOSYSTEM", events: [] }]].map do |ranges|
          record = existing.deep_dup
          if ranges
            record[:affected].first[:ranges] = ranges
          else
            record[:affected].first.delete(:ranges)
          end
          File.write(path, JSON.generate(record))

          output = capture_stdout { cmd_for("requests", "--output", dir, "--new-history").run }
          refreshed = JSON.parse(File.read(path))
          [refreshed.dig("affected", 0, "ranges", 0, "events"),
           refreshed.dig("database_specific", "upstream_evidence"), output.include?("4 history walks")]
        end
      end

      before { stub_reconciled_history(history_result(introduced: "2.30.0", fixed: nil)) }

      it "derives introductions before repairing affected records" do
        expect(outcomes).to all(eq([[{ "introduced" => "2.30.0" }], reviewed_git_evidence, true]))
      end
    end

    context "when introduction history is unavailable" do
      let(:outcomes) do
        [nil, [], [{ type: "ECOSYSTEM", events: [] }]].map do |ranges|
          record = existing.deep_dup
          if ranges
            record[:affected].first[:ranges] = ranges
          else
            record[:affected].first.delete(:ranges)
          end
          File.write(path, JSON.generate(record))
          original = File.read(path)

          output = capture_stdout { cmd_for("requests", "--output", dir, "--new-history").run }
          [File.read(path) == original, output.include?("1 history walks, 1 held")]
        end
      end

      before { stub_reconciled_history(history_result(state: :unresolved, reasons: [:history_unavailable])) }

      it "preserves affected records with changed provenance" do
        expect(outcomes).to all(eq([true, true]))
      end
    end

    context "when recomputed ranges disagree" do
      let(:original) { File.read(path) }

      before do
        File.write(path, JSON.generate(existing))
        original
        matcher = Homebrew::Vulns::Match.new
        allow(matcher).to receive(:first_fixed_version).and_return("2.29.0")
        allow(Homebrew::Vulns::Match).to receive(:new).and_return(matcher)
      end

      it "leaves a legacy terminal record unchanged" do
        output = capture_stdout { cmd_for("requests", "--output", dir, "--new-history").run }

        expect([File.read(path), Homebrew.failed?,
                output.include?("1 range-basis skips")]).to eq [original, true, true]
      end
    end

    it "cannot migrate a terminal record using today's version with --no-history" do
      existing[:affected].first[:ranges].first[:events].last[:fixed] = requests.pkg_version.to_s
      File.write(path, JSON.generate(existing))
      original = File.read(path)

      cmd_for("requests", "--output", dir, "--no-history").run

      expect([File.read(path), Homebrew.failed?]).to eq [original, true]
    end

    context "with only a matching fixed boundary" do
      let(:original) { File.read(path) }

      before do
        existing[:affected].first[:ranges].first[:events].first[:introduced] = "2.27.0"
        File.write(path, JSON.generate(existing))
        original
        matcher = Homebrew::Vulns::Match.new
        allow(matcher).to receive(:first_fixed_version).and_return("2.28.1")
        allow(Homebrew::Vulns::Match).to receive(:new).and_return(matcher)
      end

      it "does not certify a reviewed introduction" do
        output = capture_stdout { cmd_for("requests", "--output", dir, "--new-history").run }

        expect([File.read(path), Homebrew.failed?,
                output.include?("1 range-basis skips")]).to eq [original, true, true]
      end
    end

    context "when the forced history walk is unavailable" do
      let(:original) { File.read(path) }

      before do
        File.write(path, JSON.generate(existing))
        original
        matcher = Homebrew::Vulns::Match.new
        allow(matcher).to receive(:first_fixed_version).and_return(:history_unavailable)
        allow(Homebrew::Vulns::Match).to receive(:new).and_return(matcher)
      end

      it "does not adopt provenance" do
        output = capture_stdout { cmd_for("requests", "--output", dir, "--new-history").run }

        expect([File.read(path), output.include?("1 held")]).to eq [original, true]
      end
    end

    context "with a fixed-threshold override" do
      let(:original) { File.read(path) }

      before do
        existing[:database_specific][:upstream_evidence] = reviewed_git_evidence
        existing[:affected].first[:ecosystem_specific] = { upstream_fixed_in: "2.28.1" }
        File.write(path, JSON.generate(existing))
        original
        overrides_path = File.join(dir, "overrides.yml")
        File.write(overrides_path, <<~YAML)
          requests:
            advisories:
              CVE-2024-1234:
                upstream_fixed_in: "2.29.0"
        YAML
        overrides = Homebrew::Vulns::AdvisoryOverrides.from_file(Pathname(overrides_path))
        matcher = Homebrew::Vulns::Match.new(overrides:)
        allow(matcher).to receive(:first_fixed_version).and_return("2.28.1")
        allow(Homebrew::Vulns::Match).to receive(:new).and_return(matcher)

        cmd_for("requests", "--output", dir, "--new-history", "--overrides", overrides_path).run
      end

      it "does not treat the override as proof of an existing terminal range" do
        expect([File.read(path), Homebrew.failed?]).to eq [original, true]
      end
    end

    context "with reviewed ranges and provenance" do
      before do
        existing[:database_specific][:upstream_evidence] = reviewed_git_evidence
        existing[:affected].first[:ecosystem_specific] = { upstream_fixed_in: "2.29.0" }
        File.write(path, JSON.generate(existing))
        overrides_path = File.join(dir, "overrides.yml")
        File.write(overrides_path, <<~YAML)
          requests:
            advisories:
              CVE-2024-1234:
                upstream_fixed_in: "2.29.0"
        YAML

        cmd_for("requests", "--output", dir, "--new-history", "--overrides", overrides_path).run
      end

      it "accepts the fixed-threshold override" do
        refreshed = JSON.parse(File.read(path))
        expect([refreshed.dig("affected", 0, "ecosystem_specific", "upstream_fixed_in"),
                refreshed.dig("affected", 0, "ranges", 0, "events").last, Homebrew.failed?])
          .to eq ["2.29.0", { "fixed" => "2.28.1" }, false]
      end
    end

    it "adopts a legacy open record when the candidate has exactly the same range" do
      stub_osv_hit("CVE-2024-1234", fixed: "2.32.0")
      existing[:affected].first[:ranges].first[:events].pop
      File.write(path, JSON.generate(existing))

      cmd_for("requests", "--output", dir, "--new-history").run

      expect(JSON.parse(File.read(path)).dig("database_specific", "upstream_evidence")).not_to be_nil
    end

    it "rejects a fixed boundary preceding a single reviewed open introduction", :aggregate_failures do
      existing[:affected].first[:ranges].first[:events] = [{ introduced: "2.29.0" }]
      File.write(path, JSON.generate(existing))
      original = File.read(path)
      matcher = Homebrew::Vulns::Match.new
      allow(matcher).to receive(:first_fixed_version).and_return("2.28.1")
      allow(Homebrew::Vulns::Match).to receive(:new).and_return(matcher)

      expect { cmd_for("requests", "--output", dir, "--new-history").run }
        .to output(/fixed 2\.28\.1 does not follow its reviewed range/).to_stderr
      expect([File.read(path), Homebrew.failed?]).to eq [original, true]
    end
  end

  context "when a reviewed matched range basis changes" do
    let(:incompatible) do
      [
        [
          { "resource" => "multipart", "resource_purl" => "pkg:pypi/fastapi@0.109.1",
            "upstream_fixed_in" => "0.109.1" },
          { resource: "multipart", resource_purl: "pkg:pypi/python-multipart@0.0.20",
            upstream_fixed_in: "0.0.7" },
        ],
        [
          { "resource" => "marshmallow", "resource_purl" => "pkg:pypi/marshmallow@3.26.2",
            "upstream_fixed_in" => "3.26.2" },
          { resource: "marshmallow", resource_purl: "pkg:pypi/marshmallow@4.3.1",
            upstream_fixed_in: "4.1.2" },
        ],
        [
          {},
          { resource: "multipart", resource_purl: "pkg:pypi/python-multipart@0.0.20",
            upstream_fixed_in: "0.0.7" },
        ],
      ]
    end

    let(:outcomes) do
      incompatible.map do |existing_basis, incoming_basis|
        Dir.mktmpdir do |dir|
          path = File.join(dir, "BREW-requests-CVE-2024-1234.json")
          existing = {
            "id"                => "BREW-requests-CVE-2024-1234",
            "summary"           => "reviewed",
            "upstream"          => ["CVE-2024-1234"],
            "affected"          => [{
              "package"            => { "ecosystem" => "Homebrew", "name" => "requests" },
              "ranges"             => [{ "type" => "ECOSYSTEM", "events" => [
                { "introduced" => "0" }, { "fixed" => "2.28.1" }
              ] }],
              "ecosystem_specific" => existing_basis,
            }],
            "database_specific" => { "source" => "matched" },
          }
          File.write(path, JSON.generate(existing))
          emitter = Homebrew::DevCmd::AdvisoryMatch::DirEmitter.new(dir, verbose: false, close_open_ranges: true)
          errors = emitter.prepare_aliases("requests", {
            "BREW-requests-CVE-2024-1234" => ["BREW-requests-CVE-2024-1234"],
          })

          emitter.emit({
            id:                "BREW-requests-CVE-2024-1234",
            summary:           "incoming",
            upstream:          ["CVE-2024-1234"],
            affected:          [{
              package:            { ecosystem: "Homebrew", name: "requests" },
              ranges:             [{ type: "ECOSYSTEM", events: [
                { introduced: "0" }, { fixed: "3.0" }
              ] }],
              ecosystem_specific: incoming_basis,
            }],
            database_specific: { source: "matched" },
          })
          errors.empty? && JSON.parse(File.read(path)) == existing && Homebrew.failed?
        end
      end
    end

    it "fails closed" do
      expect(outcomes).to eq [true, true, true]
    end
  end

  context "when a reviewed primary package identity changes" do
    let(:dir) { mktmpdir.to_s }

    let!(:path) { File.join(dir, "BREW-requests-CVE-2024-1234.json") }

    let(:existing) do
      {
        "id"                => "BREW-requests-CVE-2024-1234",
        "summary"           => "reviewed",
        "upstream"          => ["CVE-2024-1234"],
        "affected"          => [{
          "package"            => { "ecosystem" => "Homebrew", "name" => "requests" },
          "ranges"             => [{ "type" => "ECOSYSTEM", "events" => [
            { "introduced" => "0" }, { "fixed" => "2.28.1" }
          ] }],
          "ecosystem_specific" => { "upstream_fixed_in" => "1.0" },
        }],
        "database_specific" => {
          "source"            => "matched",
          "upstream_evidence" => [{
            "strategy" => "registry",
            "key"      => "pkg:pypi/old-package@2.0",
          }],
        },
      }
    end

    let(:emitter) { Homebrew::DevCmd::AdvisoryMatch::DirEmitter.new(dir, verbose: false, close_open_ranges: true) }

    before do
      File.write(path, JSON.generate(existing))

      emitter.prepare_aliases("requests", { "BREW-requests-CVE-2024-1234" => ["BREW-requests-CVE-2024-1234"] })
    end

    it "fails closed", :aggregate_failures do
      expect do
        emitter.emit({
          id:                "BREW-requests-CVE-2024-1234",
          summary:           "incoming",
          upstream:          ["CVE-2024-1234"],
          affected:          [{
            package:            { ecosystem: "Homebrew", name: "requests" },
            ranges:             [{ type: "ECOSYSTEM", events: [
              { introduced: "0" }, { fixed: "3.0" }
            ] }],
            ecosystem_specific: { upstream_fixed_in: "1.0" },
          }],
          database_specific: {
            source:            "matched",
            upstream_evidence: [{ strategy: :registry, key: "pkg:pypi/new-package@2.0" }],
          },
        })
      end.to output(/range basis changed/).to_stderr
      expect([JSON.parse(File.read(path)), Homebrew.failed?]).to eq [existing, true]
    end
  end

  context "for the same reviewed package" do
    let(:dir) { mktmpdir.to_s }

    let(:path) { File.join(dir, "BREW-requests-CVE-2024-1234.json") }

    before do
      File.write(path, JSON.generate({
        "id"                => "BREW-requests-CVE-2024-1234",
        "summary"           => "reviewed",
        "upstream"          => ["CVE-2024-1234"],
        "affected"          => [{
          "package"            => { "ecosystem" => "Homebrew", "name" => "requests" },
          "ranges"             => [{ "type" => "ECOSYSTEM", "events" => [
            { "introduced" => "0" }, { "fixed" => "2.28.1" }
          ] }],
          "ecosystem_specific" => {
            "resource"          => "old-label",
            "resource_purl"     => "pkg:pypi/python-multipart@0.0.7",
            "upstream_fixed_in" => "0.0.7",
          },
        }],
        "database_specific" => { "source" => "matched" },
      }))
      emitter = Homebrew::DevCmd::AdvisoryMatch::DirEmitter.new(dir, verbose: false, close_open_ranges: true)
      emitter.prepare_aliases("requests", { "BREW-requests-CVE-2024-1234" => ["BREW-requests-CVE-2024-1234"] })

      emitter.emit({
        id:                "BREW-requests-CVE-2024-1234",
        summary:           "incoming",
        upstream:          ["CVE-2024-1234"],
        affected:          [{
          package:            { ecosystem: "Homebrew", name: "requests" },
          ranges:             [{ type: "ECOSYSTEM", events: [
            { introduced: "0" }, { fixed: "3.0" }
          ] }],
          ecosystem_specific: {
            resource:          "new-label",
            resource_purl:     "pkg:pypi/python-multipart@0.0.20",
            upstream_fixed_in: "0.0.7",
          },
        }],
        database_specific: { source: "matched" },
      })
    end

    it "accepts resource version and label changes" do
      refreshed = JSON.parse(File.read(path))
      expect([
        refreshed["summary"],
        refreshed.dig("affected", 0, "ecosystem_specific", "resource"),
        refreshed.dig("affected", 0, "ranges", 0, "events").last,
      ]).to eq ["incoming", "new-label", { "fixed" => "2.28.1" }]
    end
  end

  context "when an existing record is not a JSON object" do
    it "merges the candidate under the name of the existing file" do
      dir = mktmpdir.to_s
      path = File.join(dir, "BREW-requests-CVE-2024-1234.json")
      File.write(path, "[]\n")
      emitter = Homebrew::DevCmd::AdvisoryMatch::DirEmitter.new(dir, verbose: false, close_open_ranges: true)

      expect(Homebrew::Vulns::OsvExport).to receive(:merge_existing)
        .with(path, { id: "BREW-requests-CVE-2024-1234" }, close_open_ranges: true, initial_introduction: false)

      emitter.emit({ id: "BREW-requests-CVE-2024-1234" })
    end
  end

  context "for existing terminal records with unchanged provenance under --new-history" do
    let(:dir) { mktmpdir.to_s }

    let(:path) { File.join(dir, "BREW-requests-CVE-2024-1234.json") }

    before do
      stub_osv_hit("CVE-2024-1234", fixed: "2.28.1")

      record = {
        "schema_version"    => Homebrew::Vulns::OsvExport::SCHEMA_VERSION,
        "id"                => "BREW-requests-CVE-2024-1234",
        "modified"          => "2026-01-01T00:00:00Z",
        "affected"          => [{
          "package"            => { "ecosystem" => "Homebrew", "name" => "requests" },
          "ranges"             => [{ "type" => "ECOSYSTEM", "events" => [
            { "introduced" => "0" }, { "fixed" => "2.28.1" }
          ] }],
          "ecosystem_specific" => { "upstream_fixed_in" => "2.28.1" },
        }],
        "database_specific" => { "source" => "matched", "upstream_evidence" => reviewed_git_evidence },
      }
      File.write(path, JSON.generate(record))
    end

    it "skips history",
       :aggregate_failures do
      matcher = Homebrew::Vulns::Match.new
      allow(Homebrew::Vulns::Match).to receive(:new).and_return(matcher)
      expect(matcher).not_to receive(:first_fixed_version)

      expect { cmd_for("requests", "--output", dir, "--new-history").run }.to output(/0 history walks/).to_stdout
      expect(JSON.parse(File.read(path)).dig("affected", 0, "ranges", 0, "events", 1)).to eq("fixed" => "2.28.1")
    end
  end

  context "without additional OSV queries" do
    let(:matcher) { Homebrew::Vulns::Match.new }

    let(:reconcile_history_call) do
      receive(:reconcile_history).with(requests, anything, reuse_platforms: true)
                                 .exactly(4)
                                 .times
                                 .and_return(history_result)
    end

    before do
      stub_osv_hit("CVE-2024-1234", fixed: "2.28.1")
      requests.path.write <<~RUBY
        class Requests < Formula
          url "https://files.pythonhosted.org/packages/aa/bb/cc/requests-2.31.0.tar.gz"
          head "https://github.com/psf/requests.git"
        end
      RUBY

      allow(Homebrew::Vulns::Match).to receive(:new).and_return(matcher)
    end

    it "reuses an independent current formula's hits", :aggregate_failures do
      expect(matcher).to reconcile_history_call
      expect(matcher).not_to receive(:advisories_for)
      expect(Formulary).not_to receive(:from_path).with(requests.path)

      cmd_for("requests", "--json").run
    end
  end

  context "when the current source is independent" do
    let(:matcher) { Homebrew::Vulns::Match.new }

    before do
      stub_osv_hit("CVE-2024-1234", fixed: "2.28.1")
      requests.path.write "class Requests < Formula; end"

      allow(Homebrew::Vulns::Match).to receive(:new).and_return(matcher)
    end

    it "still stops at the first held platform", :aggregate_failures do
      expect(matcher).to receive(:reconcile_history).with(requests, anything, reuse_platforms: true)
                                                    .once
                                                    .and_return(history_result(state:   :unresolved,
                                                                               reasons: [:history_unavailable]))
      expect(matcher).not_to receive(:advisories_for)

      cmd_for("requests", "--json").run
    end
  end

  context "for multiple new candidates" do
    before do
      ids = %w[CVE-2024-1234 CVE-2024-5678]
      ids.each { |id| stub_osv_hit(id, fixed: "2.28.1") }
      allow(Homebrew::Vulns::OSV).to receive(:query_batch).and_return([ids.map { |id| { "id" => id } }, []])
    end

    it "queries each additional platform once" do
      matcher = Homebrew::Vulns::Match.new
      allow(matcher).to receive(:reconcile_history).and_return(history_result)
      allow(Homebrew::Vulns::Match).to receive(:new).and_return(matcher)
      expect(matcher).to receive(:advisories_for).exactly(3).times.and_call_original

      cmd_for("requests", "--json").run
    end
  end

  context "when every new candidate is unresolved" do
    let(:matcher) { Homebrew::Vulns::Match.new }

    before do
      stub_osv_hit("CVE-2024-1234", fixed: "2.28.1")

      allow(Homebrew::Vulns::Match).to receive(:new).and_return(matcher)
    end

    it "stops loading platforms", :aggregate_failures do
      expect(matcher).to receive(:reconcile_history).once
                                                    .and_return(history_result(state:   :unresolved,
                                                                               reasons: [:history_unavailable]))
      expect(matcher).not_to receive(:advisories_for)

      cmd_for("requests", "--json").run
    end
  end

  context "with a resource absent from another platform's current formula" do
    def resource_formula(version, resource_version, unknown: false)
      formula("requests") do
        T.bind(self, T.class_of(Formula))
        url "https://files.pythonhosted.org/packages/aa/bb/cc/requests-#{version}.tar.gz"
        if resource_version
          resource "certifi" do
            url unknown ? "https://example.com/certifi-#{resource_version}.tar.gz" : "https://files.pythonhosted.org/packages/aa/bb/cc/certifi-#{resource_version}.tar.gz"
          end
        end
      end
    end

    subject(:requests) { resource_formula("3.0", "1.2") }

    let(:unknown_identity) { false }
    let(:linux_history_unavailable) { false }
    let(:formerly_on_linux) { false }
    let(:history) { instance_double(Homebrew::Vulns::History) }

    def linux_resource = nil

    before do
      allow(Formulary).to receive(:from_path).with(requests.path) do
        if Homebrew::SimulateSystem.simulating_or_running_on_linux?
          resource_formula("3.0", linux_resource, unknown: unknown_identity)
        else
          requests
        end
      end
      allow(Homebrew::Vulns::OSV).to receive(:query_batch) do |packages|
        packages.map do |package|
          if package[:name] == "certifi" && !Homebrew::SimulateSystem.simulating_or_running_on_linux?
            [{ "id" => "CVE-certifi" }]
          else
            []
          end
        end
      end
      allow(Homebrew::Vulns::OSV).to receive(:vulnerability).with("CVE-certifi").and_return({
        "id" => "CVE-certifi", "affected" => [{
          "package" => { "ecosystem" => "PyPI", "name" => "certifi" },
          "ranges"  => [{ "type" => "ECOSYSTEM", "events" => [{ "introduced" => "0" }, { "fixed" => "1.2" }] }],
        }]
      })
      allow(Homebrew::Vulns::History).to receive(:new).and_return(history)
      allow(history).to receive(:platform_independent?).and_return(false)
      allow(history).to receive(:walk).with(anything, complete: true, reuse_platforms: true) do |_, **_, &block|
        linux = Homebrew::SimulateSystem.simulating_or_running_on_linux?
        resource_version = if linux
          formerly_on_linux ? "1.0" : nil
        else
          "1.2"
        end
        block.call(resource_formula("2.0", resource_version))
        block.call(resource_formula("1.0", linux ? nil : "1.0"))
        :history_unavailable if linux && linux_history_unavailable
      end
    end

    it "emits a macOS-only resource after proving its absence throughout Linux history" do
      records = JSON.parse(capture_stdout { cmd_for("requests", "--json").run })

      expect(records.fetch(0).dig("affected", 0, "ranges", 0, "events"))
        .to eq [{ "introduced" => "1.0" }, { "fixed" => "2.0" }]
    end

    context "when Linux used to ship the resource" do
      let(:formerly_on_linux) { true }

      it "includes affected Linux history even though the current resource is absent" do
        records = JSON.parse(capture_stdout { cmd_for("requests", "--json").run })

        expect(records.fetch(0).dig("affected", 0, "ranges", 0, "events"))
          .to eq [{ "introduced" => "1.0" }, { "fixed" => "3.0" }]
      end
    end

    context "when Linux history is unavailable" do
      let(:linux_history_unavailable) { true }

      it "does not infer historical absence from the current formula" do
        expect(JSON.parse(capture_stdout { cmd_for("requests", "--json").run })).to eq []
      end
    end

    context "when the resource is present but its upstream match is missing" do
      def linux_resource = "1.0"

      it "holds the candidate instead of treating a missing query result as absence" do
        expect(JSON.parse(capture_stdout { cmd_for("requests", "--json").run })).to eq []
      end
    end

    context "when the resource's identity cannot be resolved" do
      def linux_resource = "1.0"
      let(:unknown_identity) { true }

      it "holds the candidate instead of treating an unknown identity as absence" do
        expect(JSON.parse(capture_stdout { cmd_for("requests", "--json").run })).to eq []
      end
    end
  end

  context "with complete split history for a new record" do
    let(:final_fixed) { "2.31.0" }
    let(:history) { instance_double(Homebrew::Vulns::History) }
    let(:old_formulae) do
      %w[2.30.0 2.29.0 2.28.0 2.27.0].map do |version|
        formula("requests") do
          T.bind(self, T.class_of(Formula))
          url "https://files.pythonhosted.org/packages/aa/bb/cc/requests-#{version}.tar.gz"
          head "https://github.com/psf/requests.git"
        end
      end
    end

    before do
      stub_osv_hit("CVE-2024-1234", fixed: final_fixed)
      allow(Homebrew::Vulns::OSV).to receive(:vulnerability).with("CVE-2024-1234").and_return({
        "id" => "CVE-2024-1234", "affected" => [{
          "package" => { "ecosystem" => "GIT", "name" => "https://github.com/psf/requests" },
          "ranges"  => [{ "type" => "ECOSYSTEM", "events" => [
            { "introduced" => "2.27.0" }, { "fixed" => "2.28.0" },
            { "introduced" => "2.30.0" }, { "fixed" => final_fixed }
          ] }],
        }]
      })
      allow(Homebrew::Vulns::History).to receive(:new).and_return(history)
      allow(history).to receive(:platform_independent?).and_return(false)
      allow(history).to receive(:walk).with(anything, complete: true, reuse_platforms: true) do |_, **_, &block|
        old_formulae.each { |old| block.call(old) }
        nil
      end
    end

    it "emits and preserves both closed intervals on repeated daily runs" do
      Dir.mktmpdir do |dir|
        cmd_for("requests", "--output", dir, "--new-history").run
        path = File.join(dir, "BREW-requests-CVE-2024-1234.json")
        first = File.read(path)
        cmd_for("requests", "--output", dir, "--new-history").run

        expect([JSON.parse(first).dig("affected", 0, "ranges", 0, "events"), File.read(path)]).to eq [
          [{ "introduced" => "2.27.0" }, { "fixed" => "2.28.0" },
           { "introduced" => "2.30.0" }, { "fixed" => "2.31.0" }], first
        ]
      end
    end

    it "holds a new record when a later platform's complete walk is unavailable" do
      allow(history).to receive(:walk).with(anything, complete: true, reuse_platforms: true) do |_, **_, &block|
        old_formulae.each { |old| block.call(old) }
        :history_unavailable if Homebrew::SimulateSystem.simulating_or_running_on_linux?
      end

      expect(JSON.parse(capture_stdout { cmd_for("requests", "--json").run })).to eq []
    end

    context "when the final interval is open" do
      let(:final_fixed) { "2.32.0" }

      it "emits all events and derives fix metadata from the final interval" do
        record = JSON.parse(capture_stdout { cmd_for("requests", "--json").run }).fetch(0)
        affected = record.fetch("affected").fetch(0)

        expect([affected.dig("ranges", 0, "events"), affected.fetch("ecosystem_specific")]).to eq [
          [{ "introduced" => "2.27.0" }, { "fixed" => "2.28.0" }, { "introduced" => "2.30.0" }],
          { "fix" => nil, "range_state" => "affected", "upstream_fixed_in" => "2.32.0" },
        ]
      end
    end
  end

  shared_context "with a requests advisory" do
    let(:matcher) { Homebrew::Vulns::Match.new }
    let(:dir) { mktmpdir.to_s }
    let(:path) { File.join(dir, "BREW-requests-CVE-2024-1234.json") }

    before { allow(Homebrew::Vulns::Match).to receive(:new).and_return(matcher) }
  end

  context "with a new record and both historical boundaries" do
    include_context "with a requests advisory"

    before { stub_osv_hit("CVE-2024-1234", fixed: "2.28.1") }

    it "uses both historical boundaries for a new record with --new-history", :aggregate_failures do
      expect(matcher).to receive(:reconcile_history).exactly(4).times.and_return(history_result)
      expect { cmd_for("requests", "--output", dir, "--new-history").run }.to output(/4 history walks/).to_stdout
      expect(JSON.parse(File.read(path)).dig("affected", 0, "ranges", 0, "events"))
        .to eq([{ "introduced" => "2.27.0" }, { "fixed" => "2.28.1" }])
    end
  end

  context "without reopening reviewed terminal ranges" do
    let(:dir) { mktmpdir.to_s }

    before do
      stub_osv_hit("CVE-2024-1234", fixed: "2.28.1")
      matcher = Homebrew::Vulns::Match.new
      allow(matcher).to receive(:reconcile_history).and_return(history_result(introduced: "2.27.0"))
      allow(Homebrew::Vulns::Match).to receive(:new).and_return(matcher)
    end

    it "repairs mixed ranges using an initial interval" do
      path = File.join(dir, "BREW-requests-CVE-2024-1234.json")
      reviewed = [{ "introduced" => "2.20.0" }, { "fixed" => "2.26.0" }]
      File.write(path, JSON.generate({
        "id"                => "BREW-requests-CVE-2024-1234",
        "affected"          => [{
          "package"            => { "ecosystem" => "Homebrew", "name" => "requests" },
          "ranges"             => [
            { "type" => "ECOSYSTEM", "events" => reviewed },
            { "type" => "ECOSYSTEM", "events" => [] },
          ],
          "ecosystem_specific" => { "upstream_fixed_in" => "2.28.1" },
        }],
        "database_specific" => { "source" => "matched", "upstream_evidence" => reviewed_git_evidence },
      }))

      cmd_for("requests", "--output", dir, "--new-history").run

      expect(JSON.parse(File.read(path)).dig("affected", 0, "ranges")).to eq [
        { "type" => "ECOSYSTEM", "events" => reviewed },
        { "type" => "ECOSYSTEM", "events" => [{ "introduced" => "2.27.0" }, { "fixed" => "2.28.1" }] },
      ]
    end
  end

  context "with unavailable formula history for a new record" do
    include_context "with a requests advisory"

    before { stub_osv_hit("CVE-2024-1234", fixed: "2.28.1") }

    let(:unresolved) do
      history_result(state:   :unresolved,
                     reasons: [:history_unavailable])
    end

    it "skips a new record when formula history is unavailable", :aggregate_failures do
      expect(matcher).to receive(:reconcile_history).once.and_return(unresolved)
      report = /1 held.*Held candidates by reason:\n    history_unavailable: 1\n      requests: 1/m
      expect { cmd_for("requests", "--output", dir, "--new-history").run }
        .to output(/formula history is unavailable.*skipping automatic update/).to_stderr.and output(report).to_stdout
      expect(Dir.glob(File.join(dir, "*.json"))).to be_empty
    end
  end

  context "when its introduction cannot be established" do
    let(:dir) { mktmpdir.to_s }

    before do
      stub_osv_hit("CVE-2024-1234", fixed: "2.28.1")
      matcher = Homebrew::Vulns::Match.new
      allow(matcher).to receive(:reconcile_history)
        .and_return(history_result(state: :unresolved, reasons: [:history_unavailable]))
      allow(Homebrew::Vulns::Match).to receive(:new).and_return(matcher)
    end

    it "does not emit a fixed record", :aggregate_failures do
      expect do
        expect { cmd_for("requests", "--output", dir, "--new-history").run }
          .to output(/formula history is unavailable.*history_unavailable.*skipping automatic update/).to_stderr
      end.to output(/1 history walks, 1 held/).to_stdout
      expect(Dir.glob(File.join(dir, "*.json"))).to be_empty
    end
  end

  context "when the introduction cannot be established" do
    before do
      stub_osv_hit("CVE-2024-1234", fixed: "2.32.0")
      matcher = Homebrew::Vulns::Match.new
      allow(matcher).to receive(:reconcile_history)
        .and_return(history_result(state: :unresolved, reasons: [:history_unavailable]))
      allow(Homebrew::Vulns::Match).to receive(:new).and_return(matcher)
    end

    it "does not emit an affected JSON record" do
      expect(JSON.parse(capture_stdout { cmd_for("requests", "--json").run })).to eq []
    end
  end

  context "with a reviewed introduction" do
    include_context "with a requests advisory"

    before do
      stub_osv_hit("CVE-2024-1234", fixed: "2.32.0")
      File.write(path, JSON.generate({
        "id"                => "BREW-requests-CVE-2024-1234",
        "affected"          => [{
          "package"            => { "ecosystem" => "Homebrew", "name" => "requests" },
          "ranges"             => [{ "type" => "ECOSYSTEM", "events" => [{ "introduced" => "2.29.0" }] }],
          "ecosystem_specific" => { "upstream_fixed_in" => "2.32.0" },
        }],
        "database_specific" => { "source" => "matched", "upstream_evidence" => reviewed_git_evidence },
      }))
    end

    it "preserves the reviewed introduction of an existing affected record", :aggregate_failures do
      expect(matcher).not_to receive(:first_introduced_version)
      cmd_for("requests", "--output", dir, "--new-history").run

      expect(JSON.parse(File.read(path)).dig("affected", 0, "ranges", 0, "events"))
        .to eq([{ "introduced" => "2.29.0" }])
    end
  end

  context "with held candidates" do
    let(:dir) { mktmpdir.to_s }

    let(:emitter) { Homebrew::DevCmd::AdvisoryMatch::DirEmitter.new(dir, verbose: false, close_open_ranges: false) }

    before do
      emitter.record_held("requests", [:uncomparable_source])
      emitter.record_held("curl", [:uncomparable_source])
      emitter.record_held("requests", [:conflicting_upstream, :uncomparable_source])
    end

    it "summarises them deterministically by reason and formula" do
      expect { emitter.finish }.to output(<<~EOS).to_stdout
        ==> 0 records written to #{dir} (0 unchanged, 0 generated left as-is, 0 history walks, 3 held, 0 range-basis skips)
          Held candidates by reason:
            conflicting_upstream: 1
              requests: 1
            uncomparable_source: 3
              curl: 1
              requests: 2
      EOS
    end
  end

  context "with unavailable history for an open range" do
    include_context "with a requests advisory"

    let(:existing) do
      {
        "id"                => "BREW-requests-CVE-2024-1234",
        "affected"          => [{
          "package" => { "ecosystem" => "Homebrew", "name" => "requests" },
          "ranges"  => [{ "type" => "ECOSYSTEM", "events" => [{ "introduced" => "1.0" }] }],
        }],
        "database_specific" => { "source" => "matched" },
      }
    end

    before do
      stub_osv_hit("CVE-2024-1234", fixed: "2.28.1")
      File.write(path, JSON.generate(existing))
    end

    it "leaves an existing open range unchanged when formula history is unavailable", :aggregate_failures do
      expect(matcher).to receive(:first_fixed_version).and_return(:history_unavailable)
      expect { cmd_for("requests", "--output", dir, "--new-history").run }
        .to output(/formula history is unavailable; skipping automatic update/).to_stderr
      expect([JSON.parse(File.read(path)), Homebrew.failed?]).to eq [existing, false]
    end
  end

  context "with an affected current version" do
    include_context "with a requests advisory"

    let(:existing) do
      {
        "id"                => "BREW-requests-CVE-2024-1234",
        "affected"          => [{
          "package" => { "ecosystem" => "Homebrew", "name" => "requests" },
          "ranges"  => [{ "type" => "ECOSYSTEM", "events" => [{ "introduced" => "1.0" }] }],
        }],
        "database_specific" => { "source" => "matched" },
      }
    end

    before do
      stub_osv_hit("CVE-2024-1234", fixed: "2.28.1")
      File.write(path, JSON.generate(existing))
    end

    it "leaves an existing open range unchanged while the current version has an affected build",
       :aggregate_failures do
      expect(matcher).to receive(:first_fixed_version).and_return(:shared_fixed_version)
      expect { cmd_for("requests", "--output", dir, "--new-history").run }
        .to output(/also has an affected build; skipping automatic update until a later version/).to_stderr
        .and output(/1 held.*shared_fixed_version: 1\n      requests: 1/m).to_stdout
      expect([JSON.parse(File.read(path)), Homebrew.failed?]).to eq [existing, false]
    end
  end

  context "with an unknown history result" do
    include_context "with a requests advisory"

    before do
      stub_osv_hit("CVE-2024-1234", fixed: "2.28.1")
      File.write(File.join(dir, "BREW-requests-CVE-2024-1234.json"), JSON.generate({
        "id" => "BREW-requests-CVE-2024-1234", "database_specific" => { "source" => "matched" },
        "affected" => [{ "package" => { "ecosystem" => "Homebrew", "name" => "requests" },
                         "ranges"  => [{ "type" => "ECOSYSTEM", "events" => [{ "introduced" => "0" }] }] }]
      }))
    end

    it "rejects an unknown fixed-history result", :aggregate_failures do
      expect(matcher).to receive(:first_fixed_version).and_return(:future_result)
      expect { cmd_for("requests", "--output", dir, "--new-history").run }
        .to raise_error(TypeError, /unexpected fixed-history result: :future_result/)
    end
  end

  context "with a matched record without ranges" do
    include_context "with a requests advisory"

    before do
      stub_osv_hit("CVE-2024-1234", fixed: "2.28.1")
      File.write(path, JSON.generate({
        "id"                => "BREW-requests-CVE-2024-1234",
        "affected"          => [{
          "package"            => { "ecosystem" => "Homebrew", "name" => "requests" },
          "ecosystem_specific" => { "upstream_fixed_in" => "2.28.1" },
        }],
        "database_specific" => {
          "source"            => "matched",
          "upstream_evidence" => reviewed_git_evidence,
        },
      }))
    end

    it "walks history when an existing matched record has no ranges", :aggregate_failures do
      expect(matcher).to receive(:reconcile_history).exactly(4).times.and_return(history_result)
      cmd_for("requests", "--output", dir, "--new-history").run
      expect(JSON.parse(File.read(path)).dig("affected", 0, "ranges", 0, "events"))
        .to eq([{ "introduced" => "2.27.0" }, { "fixed" => "2.28.1" }])
    end
  end

  context "with a fixed open range" do
    include_context "with a requests advisory"

    before do
      stub_osv_hit("CVE-2024-1234", fixed: "2.28.1")
      File.write(path, JSON.generate({
        "id"                => "BREW-requests-CVE-2024-1234",
        "affected"          => [{
          "package"            => { "ecosystem" => "Homebrew", "name" => "requests" },
          "ranges"             => [{ "type" => "ECOSYSTEM", "events" => [{ "introduced" => "1.0" }] }],
          "ecosystem_specific" => { "upstream_fixed_in" => "2.28.1" },
        }],
        "database_specific" => {
          "source"            => "matched",
          "upstream_evidence" => reviewed_git_evidence,
        },
      }))
    end

    it "walks history and closes an existing open range with --new-history", :aggregate_failures do
      expect(matcher).to receive(:first_fixed_version).and_return("2.28.1")
      expect { cmd_for("requests", "--output", dir, "--new-history").run }.to output(/1 history walks/).to_stdout
      expect(JSON.parse(File.read(path)).dig("affected", 0, "ranges", 0, "events"))
        .to eq([{ "introduced" => "1.0" }, { "fixed" => "2.28.1" }])
    end

    it "leaves an existing open range open when history shows it was never affected", :aggregate_failures do
      original = File.read(path)
      expect(matcher).to receive(:first_fixed_version).and_return(:never_affected)

      expect { cmd_for("requests", "--output", dir, "--new-history").run }
        .to output(/0 records written.*1 history walks/).to_stdout
      expect(File.read(path)).to eq original
    end

    it "leaves an existing open range for review with --no-history", :aggregate_failures do
      original = File.read(path)

      expect { cmd_for("requests", "--output", dir, "--no-history").run }.to output(
        "Warning: BREW-requests-CVE-2024-1234: reviewed range transition needs history; leaving it unchanged\n",
      ).to_stderr
      expect(File.read(path)).to eq original
    end
  end

  context "with a reintroduced terminal range" do
    include_context "with a requests advisory"

    before do
      stub_osv_hit("CVE-2024-1234", fixed: "2.32.0")
      File.write(path, JSON.generate({
        "id"                => "BREW-requests-CVE-2024-1234",
        "affected"          => [{
          "package"            => { "ecosystem" => "Homebrew", "name" => "requests" },
          "ranges"             => [{ "type" => "ECOSYSTEM", "events" => [
            { "introduced" => "0" }, { "fixed" => "2.30.0" }
          ] }],
          "ecosystem_specific" => { "range_state" => "fixed", "upstream_fixed_in" => "2.32.0" },
        }],
        "database_specific" => {
          "source"            => "matched",
          "upstream_evidence" => reviewed_git_evidence,
        },
      }))
    end

    it "walks history and reopens an existing terminal range with --new-history", :aggregate_failures do
      expect(matcher).to receive(:first_reintroduced_version).and_return("2.31.0")
      expect { cmd_for("requests", "--output", dir, "--new-history").run }.to output(/1 history walks/).to_stdout
      expect(JSON.parse(File.read(path)).dig("affected", 0, "ranges", 0, "events"))
        .to eq([{ "introduced" => "0" }, { "fixed" => "2.30.0" }, { "introduced" => "2.31.0" }])
    end
  end

  context "with an unproven reintroduction" do
    include_context "with a requests advisory"

    let(:existing) do
      {
        "id"                => "BREW-requests-CVE-2024-1234",
        "affected"          => [{
          "package"            => { "ecosystem" => "Homebrew", "name" => "requests" },
          "ranges"             => [{ "type" => "ECOSYSTEM", "events" => [
            { "introduced" => "0" }, { "fixed" => "2.30.0" }
          ] }],
          "ecosystem_specific" => { "upstream_fixed_in" => "2.32.0" },
        }],
        "database_specific" => {
          "source"            => "matched",
          "upstream_evidence" => reviewed_git_evidence,
        },
      }
    end

    before do
      stub_osv_hit("CVE-2024-1234", fixed: "2.32.0")
      File.write(path, JSON.generate(existing))
    end

    it "leaves a terminal range unchanged when history cannot prove a reintroduction", :aggregate_failures do
      expect(matcher).to receive(:first_reintroduced_version).and_return(:not_reintroduced)
      expect { cmd_for("requests", "--output", dir, "--new-history").run }
        .to output(/could not find a prior non-affected version/).to_stderr
      expect(JSON.parse(File.read(path))).to eq existing
      expect(Homebrew.failed?).to be true
    end
  end

  context "without failing the run" do
    let(:dir) { mktmpdir.to_s }

    let(:path) { File.join(dir, "BREW-requests-CVE-2024-1234.json") }

    before do
      stub_osv_hit("CVE-2024-1234", fixed: "2.32.0")
      matcher = Homebrew::Vulns::Match.new
      allow(matcher).to receive(:first_reintroduced_version).and_return(:history_unavailable)
      allow(Homebrew::Vulns::Match).to receive(:new).and_return(matcher)
    end

    it "holds unavailable reintroduction history" do
      original = JSON.generate({
        "id"                => "BREW-requests-CVE-2024-1234",
        "affected"          => [{
          "package"            => { "ecosystem" => "Homebrew", "name" => "requests" },
          "ranges"             => [{ "type" => "ECOSYSTEM", "events" => [
            { "introduced" => "0" }, { "fixed" => "2.30.0" }
          ] }],
          "ecosystem_specific" => { "upstream_fixed_in" => "2.32.0" },
        }],
        "database_specific" => {
          "source"            => "matched",
          "upstream_evidence" => reviewed_git_evidence,
        },
      })
      File.write(path, original)
      output = capture_stdout { cmd_for("requests", "--output", dir, "--new-history").run }

      expect([File.read(path), Homebrew.failed?, output.include?("1 held")])
        .to eq [original, false, true]
    end
  end

  context "with a disputed reintroduction boundary" do
    include_context "with a requests advisory"

    let(:existing) do
      {
        "id"                => "BREW-requests-CVE-2024-1234",
        "affected"          => [{
          "package"            => { "ecosystem" => "Homebrew", "name" => "requests" },
          "ranges"             => [{ "type" => "ECOSYSTEM", "events" => [
            { "introduced" => "0" }, { "fixed" => "2.30.0" }
          ] }],
          "ecosystem_specific" => { "upstream_fixed_in" => "2.32.0" },
        }],
        "database_specific" => { "source" => "matched", "upstream_evidence" => reviewed_git_evidence },
      }
    end

    before do
      stub_osv_hit("CVE-2024-1234", fixed: "2.32.0")
      File.write(path, JSON.generate(existing))
    end

    it "leaves a terminal range unchanged when the new boundary precedes the reviewed boundary",
       :aggregate_failures do
      expect(matcher).to receive(:first_reintroduced_version).and_return("2.29.0")
      expect { cmd_for("requests", "--output", dir, "--new-history").run }
        .to output(/reintroduction 2\.29\.0 does not follow its reviewed range/).to_stderr
      expect(JSON.parse(File.read(path))).to eq existing
      expect(Homebrew.failed?).to be true
    end
  end

  context "with a malformed existing record" do
    include_context "with a requests advisory"

    before do
      stub_osv_hit("CVE-2024-1234", fixed: "2.28.1")
      File.write(path, "{")
    end

    it "fails closed when an existing record is malformed", :aggregate_failures do
      expect(matcher).not_to receive(:first_fixed_version)
      expect { cmd_for("requests", "--output", dir, "--new-history").run }.to output(/malformed alias/).to_stderr
      expect(File.read(path)).to eq "{"
      expect(Homebrew.failed?).to be true
    end
  end

  it "does not walk history for a new record with --no-history" do
    stub_osv_hit("CVE-2024-1234", fixed: "2.28.1")
    matcher = Homebrew::Vulns::Match.new
    expect(matcher).not_to receive(:first_fixed_version)
    allow(Homebrew::Vulns::Match).to receive(:new).and_return(matcher)

    Dir.mktmpdir { |dir| cmd_for("requests", "--output", dir, "--no-history").run }
  end

  context "with an open range and --no-history" do
    include_context "with a requests advisory"

    before do
      stub_osv_hit("CVE-2024-1234", fixed: "2.28.1")
      File.write(path, JSON.generate({
        "id"                => "BREW-requests-CVE-2024-1234",
        "affected"          => [{
          "package" => { "ecosystem" => "Homebrew", "name" => "requests" },
          "ranges"  => [{ "type" => "ECOSYSTEM", "events" => [{ "introduced" => "1.0" }] }],
        }],
        "database_specific" => { "source" => "matched" },
      }))
    end

    it "does not close an existing open range with --no-history", :aggregate_failures do
      expect(matcher).not_to receive(:first_fixed_version)
      cmd_for("requests", "--output", dir, "--no-history").run
      expect(JSON.parse(File.read(path)).dig("affected", 0, "ranges", 0, "events")).to eq([{ "introduced" => "1.0" }])
    end
  end

  context "with --no-history and an existing terminal range" do
    let(:dir) { mktmpdir.to_s }

    before { stub_osv_hit("CVE-2024-1234", fixed: "2.32.0") }

    it "does not rewrite the range as affected" do
      path = File.join(dir, "BREW-requests-CVE-2024-1234.json")
      existing = {
        "id"                => "BREW-requests-CVE-2024-1234",
        "affected"          => [{
          "package"            => { "ecosystem" => "Homebrew", "name" => "requests" },
          "ranges"             => [{ "type" => "ECOSYSTEM", "events" => [
            { "introduced" => "0" }, { "fixed" => "2.30.0" }
          ] }],
          "ecosystem_specific" => { "range_state" => "fixed" },
        }],
        "database_specific" => { "source" => "matched" },
      }
      File.write(path, JSON.generate(existing))

      cmd_for("requests", "--output", dir, "--no-history").run

      expect(JSON.parse(File.read(path))).to eq existing
    end
  end

  context "with a newly matched affected version" do
    include_context "with a requests advisory"

    before { stub_osv_hit("CVE-2024-1234", fixed: "2.32.0") }

    let(:history) { history_result(introduced: "2.30.0", fixed: nil) }

    it "derives the introduction for a new record that is still affected", :aggregate_failures do
      expect(matcher).not_to receive(:first_fixed_version)
      expect(matcher).to receive(:reconcile_history).exactly(4).times.and_return(history)
      expect { cmd_for("requests", "--output", dir, "--new-history").run }.to output(/4 history walks/).to_stdout
      expect(JSON.parse(File.read(path)).dig("affected", 0, "ranges", 0, "events"))
        .to eq([{ "introduced" => "2.30.0" }])
    end

    it "holds a new record when a later platform's formula cannot be loaded", :aggregate_failures do
      allow(Formulary).to receive(:from_path).with(requests.path).and_raise("boom")
      expect(matcher).to receive(:reconcile_history).once.and_return(history)

      expect { cmd_for("requests", "--output", dir, "--new-history").run }.to output(
        %r{requests \(\w+/intel\): boom.*complete history requires review \(platform_unavailable\)}m,
      ).to_stderr
      expect(File).not_to exist(path)
    end
  end

  it "drops :not_applicable hits instead of emitting them as open ranges" do
    allow(Homebrew::Vulns::OSV).to receive(:query_batch).and_return([[{ "id" => "CVE-2024-1234" }], []])
    allow(Homebrew::Vulns::OSV).to receive(:vulnerability).with("CVE-2024-1234").and_return(
      { "id" => "CVE-2024-1234", "affected" => [{
        "package" => { "ecosystem" => "GIT", "name" => "https://github.com/psf/requests" },
        "ranges"  => [{ "type"   => "ECOSYSTEM",
                        "events" => [{ "introduced" => "3.0.0" }, { "fixed" => "3.0.4" }] }],
      }] },
    )

    expect(JSON.parse(capture_stdout { cmd_for("requests", "--json", "--no-history").run })).to eq []
  end

  context "with an ambiguous current prerelease" do
    subject(:matcher) { Homebrew::Vulns::Match.new }

    let(:current) do
      formula("openclaw-cli", url: "https://registry.npmjs.org/openclaw/-/openclaw-2026.2.22-2.tgz")
    end

    before do
      allow(Homebrew::Vulns::OSV).to receive(:query_batch).and_return([[{ "id" => "CVE-2026-22217" }]])
      allow(Homebrew::Vulns::OSV).to receive(:vulnerability).with("CVE-2026-22217").and_return({
        "id" => "CVE-2026-22217", "summary" => "Current upstream summary", "affected" => [{
          "package" => { "ecosystem" => "npm", "name" => "openclaw" },
          "ranges"  => [{ "type" => "SEMVER", "events" => [{ "introduced" => "2026.2.22" }] }],
        }]
      })
      allow(Homebrew::Vulns::Match).to receive(:new).and_return(matcher)
    end

    def run_with_state_override(dir)
      overrides_path = File.join(dir, "overrides.yml")
      File.write(overrides_path, <<~YAML)
        openclaw-cli:
          advisories:
            CVE-2026-22217:
              range_state: affected
      YAML
      cmd_for("openclaw-cli", "--output", dir, "--new-history", "--overrides", overrides_path,
              formulae: [current]).run
    end

    it "emits the current ambiguity as a JSON review lead instead of dropping the hit", :aggregate_failures do
      expect(matcher).not_to receive(:first_fixed_version)
      expect(matcher).not_to receive(:first_introduced_version)
      records = JSON.parse(capture_stdout { cmd_for("openclaw-cli", "--json", formulae: [current]).run })

      expect([records.length, records.dig(0, "database_specific", "confidence"),
              records.dig(0, "affected", 0, "ecosystem_specific"),
              records.dig(0, "database_specific", "review_reason")])
        .to eq [1, "medium", { "fix" => nil }, "prerelease_boundary"]
    end

    context "with a new candidate under --new-history" do
      let(:dir) { mktmpdir.to_s }

      let(:paths) { Dir.glob(File.join(dir, "*.json")) }

      let(:record) { JSON.parse(File.read(paths.fetch(0))) }

      it "writes an uncomparable lead", :aggregate_failures do
        expect(matcher).not_to receive(:first_fixed_version)
        expect(matcher).not_to receive(:first_introduced_version)
        cmd_for("openclaw-cli", "--output", dir, "--new-history", formulae: [current]).run
        expect(paths.length).to eq 1
        expect([record.dig("database_specific", "confidence"), record.dig("affected", 0, "ecosystem_specific"),
                record.dig("database_specific", "review_reason")]).to eq ["medium", { "fix" => nil },
                                                                          "prerelease_boundary"]
      end
    end

    context "with a reviewed record missing a review reason" do
      subject(:record_path) { write_test_file(Pathname(dir)/"#{record.fetch(:id)}.json", JSON.generate(record)) }

      let(:record) { matcher.to_brew_record(current, matcher.advisories_for(current).fetch(0)) }

      let(:dir) { mktmpdir.to_s }

      let(:updated) { JSON.parse(record_path.read) }

      before do
        record[:database_specific].delete(:review_reason)
        record[:summary] = "Before review"
        record[:affected].fetch(0)[:ranges].fetch(0)[:events] = [{ introduced: "2026.2.22-2" }]
        record[:affected].fetch(0)[:ecosystem_specific] = { range_state: "affected", fix: nil }

        allow(Homebrew::Vulns::Match).to receive(:new).and_call_original

        record_path
      end

      it "refreshes a reviewed interval after a state override resolves current ambiguity", :aggregate_failures do
        expect(FormulaVersions).not_to receive(:new)
        expect { run_with_state_override(dir) }
          .to output(/1 records written.*0 history walks/).to_stdout.and output("").to_stderr
        expect([updated["summary"], updated.dig("affected", 0, "ranges", 0, "events"),
                updated.dig("affected", 0, "ecosystem_specific", "range_state"),
                updated.dig("database_specific", "review_reason"), Homebrew.failed?])
          .to eq ["Current upstream summary", [{ "introduced" => "2026.2.22-2" }], "affected", nil, false]
      end
    end

    context "with a new candidate and a state override" do
      let(:dir) { mktmpdir.to_s }

      before { allow(Homebrew::Vulns::Match).to receive(:new).and_call_original }

      it "still requires reviewed ranges for a new record with an ambiguous state override", :aggregate_failures do
        expect(FormulaVersions).not_to receive(:new)
        expect { run_with_state_override(dir) }
          .to output(/state override cannot be checked against upstream history.*Review its ranges and provenance/m)
          .to_stderr
        expect(Dir.glob(File.join(dir, "*.json"))).to be_empty
      end
    end

    def with_reviewed_prerelease_record(state)
      expect(matcher).not_to receive(:first_fixed_version)
      expect(matcher).not_to receive(:first_introduced_version)
      hit = matcher.advisories_for(current).fetch(0)
      record = matcher.to_brew_record(current, hit)
      record[:affected].fetch(0)[:ecosystem_specific] = { range_state: "affected", fix: nil }
      if state == :terminal
        record[:affected].fetch(0)[:ranges].fetch(0)[:events] << { fixed: "2026.2.23" }
        record[:affected].fetch(0)[:ecosystem_specific] = { range_state: "fixed", fix: "bump" }
      end
      original = JSON.generate(record)
      Dir.mktmpdir do |dir|
        path = File.join(dir, "#{record.fetch(:id)}.json")
        File.write(path, original)
        expect { cmd_for("openclaw-cli", "--output", dir, "--new-history", formulae: [current]).run }
          .to output(/prerelease_boundary.*leaving.*unchanged/).to_stderr
        yield path, original
      end
    end

    it "leaves a reviewed open record intact when the current version becomes ambiguous" do
      with_reviewed_prerelease_record(:open) do |path, original|
        expect([File.read(path), Homebrew.failed?]).to eq [original, false]
      end
    end

    it "leaves a reviewed terminal record intact when the current version becomes ambiguous" do
      with_reviewed_prerelease_record(:terminal) do |path, original|
        expect([File.read(path), Homebrew.failed?]).to eq [original, false]
      end
    end
  end

  context "with an existing source: generated record" do
    let(:dir) { mktmpdir.to_s }

    let(:path) { File.join(dir, "BREW-requests-CVE-2024-1234.json") }

    let(:matcher) { Homebrew::Vulns::Match.new }

    before do
      stub_osv_hit("CVE-2024-1234", fixed: "2.28.1")

      File.write(path, JSON.generate({ "id"                => "BREW-requests-CVE-2024-1234",
                                       "database_specific" => { "source" => "generated" },
                                       "affected"          => [{
                                         "package"            => { "ecosystem" => "Homebrew", "name" => "requests" },
                                         "ecosystem_specific" => { "fix" => "patch" },
                                       }] }))
    end

    it "does not overwrite the record", :aggregate_failures do
      expect(matcher).not_to receive(:first_fixed_version)
      allow(Homebrew::Vulns::Match).to receive(:new).and_return(matcher)

      expect { cmd_for("requests", "--output", dir, "--new-history").run }
        .to output(/0 records written.*1 generated left as-is/).to_stdout
      expect(JSON.parse(File.read(path)).dig("affected", 0, "ecosystem_specific", "fix")).to eq "patch"
    end
  end

  it "emits records as JSON with --json", :aggregate_failures do
    stub_osv_hit("GHSA-old", aliases: ["CVE-2024-1234"], fixed: "2.28.1")

    records = JSON.parse(capture_stdout { cmd_for("requests", "--json", "--no-history").run })
    expect(records.length).to eq 1
    expect(records.first["id"]).to eq "BREW-requests-CVE-2024-1234"
    expect(records.first["upstream"]).to contain_exactly("CVE-2024-1234", "GHSA-old")
  end

  it "prints a per-hit summary in text mode" do
    stub_osv_hit("CVE-2024-1234", fixed: "2.28.1")

    expect { cmd_for("requests", "--no-history").run }
      .to output(/requests 2\.31\.0.*CVE-2024-1234 \[git, high\].*fixed \(upstream 2\.28\.1\).*1 candidate/m)
      .to_stdout
  end

  context "when summarising hits in text mode" do
    def stub_osv_range(type, events)
      allow(Homebrew::Vulns::OSV).to receive(:query_batch).and_return([[{ "id" => "CVE-2024-1234" }], []])
      allow(Homebrew::Vulns::OSV).to receive(:vulnerability).with("CVE-2024-1234").and_return(
        { "id" => "CVE-2024-1234", "affected" => [{
          "package" => { "ecosystem" => "GIT", "name" => "https://github.com/psf/requests" },
          "ranges"  => [{ "type" => type, "events" => events }],
        }] },
      )
    end

    it "reports a formula without advisories" do
      allow(Homebrew::Vulns::OSV).to receive(:query_batch).and_return([[], []])

      expect { cmd_for("requests", "--no-history").run }
        .to output("==> requests 2.31.0\n  No advisories matched.\n==> 0 candidate records\n").to_stdout
    end

    it "labels an affected version with its upstream fix" do
      stub_osv_range("ECOSYSTEM", [{ "introduced" => "0" }, { "fixed" => "2.32.0" }])

      expect { cmd_for("requests", "--no-history").run }
        .to output(/^  CVE-2024-1234 \[git, high\] UNKNOWN AFFECTED, upstream fix 2\.32\.0$/).to_stdout
    end

    it "labels a version outside the affected range as not applicable" do
      stub_osv_range("ECOSYSTEM", [{ "introduced" => "3.0.0" }, { "fixed" => "3.0.4" }])

      expect { cmd_for("requests", "--no-history").run }
        .to output(/^  CVE-2024-1234 \[git, high\] UNKNOWN not applicable$/).to_stdout
    end

    it "labels a hit whose range cannot be compared" do
      stub_osv_range("GIT", [{ "introduced" => "0" }, { "fixed" => "f" * 40 }])

      expect { cmd_for("requests", "--no-history").run }
        .to output(/^  CVE-2024-1234 \[git, medium\] UNKNOWN uncomparable$/).to_stdout
    end
  end

  context "with --repology=<file>" do
    let(:dir) { mktmpdir.to_s }

    before { stub_osv_hit("CVE-2024-1234", fixed: "2.28.1") }

    it "loads the index from the file instead of the published feed", :aggregate_failures do
      path = File.join(dir, "repology.json")
      File.write(path, JSON.generate({ "meta" => {}, "formulae" => {} }))
      expect(Homebrew::Vulns::Repology).not_to receive(:load)

      records = JSON.parse(capture_stdout { cmd_for("requests", "--json", "--no-history", "--repology", path).run })
      expect(records.first["id"]).to eq "BREW-requests-CVE-2024-1234"
    end
  end

  context "with --overrides=<file>" do
    let(:dir) { mktmpdir.to_s }

    let(:path) { File.join(dir, "overrides.yml") }

    before do
      stub_osv_hit("CVE-2024-1234", fixed: "2.31.0")

      File.write(path, <<~YAML)
        requests:
          advisories:
            CVE-2024-1234:
              range_state: affected
              upstream_fixed_in:
      YAML
    end

    it "loads reviewed candidate corrections from the file", :aggregate_failures do
      records = JSON.parse(capture_stdout { cmd_for("requests", "--json", "--no-history", "--overrides", path).run })
      affected = records.first.fetch("affected").first
      expect(affected.dig("ranges", 0, "events")).to eq [{ "introduced" => "0" }]
      expect(affected.fetch("ecosystem_specific")).to eq("fix" => nil, "range_state" => "affected")
    end
  end

  def records_with_override(state)
    path = mktmpdir/"overrides.yml"
    File.write(path, <<~YAML)
      requests:
        advisories:
          CVE-2024-1234:
            range_state: #{state}
    YAML
    JSON.parse(capture_stdout { cmd_for("requests", "--json", "--overrides", path.to_s).run })
  end

  context "when the state override disagrees with upstream history" do
    let(:warning) { /state override disagrees with upstream history.*Review its ranges and provenance together/m }

    test_each_hash({ "affected" => "2.28.1", "fixed" => "2.32.0" }) do |state, fixed|
      it "requires manual ranges for a new #{state} record" do
        stub_osv_hit("CVE-2024-1234", fixed:)
        aggregate_failures do
          expect(FormulaVersions).not_to receive(:new)
          expect { expect(records_with_override(state)).to eq [] }.to output(warning).to_stderr
        end
      end
    end
  end

  context "with an advisory that specifies only Git revisions" do
    before do
      allow(Homebrew::Vulns::OSV).to receive(:query_batch).and_return([[{ "id" => "CVE-2024-1234" }], []])
      allow(Homebrew::Vulns::OSV).to receive(:vulnerability).with("CVE-2024-1234").and_return(
        { "id" => "CVE-2024-1234", "affected" => [{
          "package" => { "ecosystem" => "GIT", "name" => "https://github.com/psf/requests" },
          "ranges"  => [{ "type"   => "GIT",
                          "events" => [{ "introduced" => "0" }, { "fixed" => "f" * 40 }] }],
        }] },
      )
    end

    it "distinguishes uncheckable evidence from a state override conflicting with upstream history",
       :aggregate_failures do
      expect(FormulaVersions).not_to receive(:new)
      expect { expect(records_with_override("affected")).to eq [] }.to output(
        /state override cannot be checked against upstream history.*Review its ranges and provenance together/m,
      ).to_stderr
    end
  end

  context "with an affected override and an existing record" do
    let(:dir) { mktmpdir.to_s }

    let(:overrides_path) { File.join(dir, "overrides.yml") }

    let(:record_path) { File.join(dir, "BREW-requests-CVE-2024-1234.json") }

    let(:affected) { JSON.parse(File.read(record_path)).fetch("affected").first }

    before do
      stub_osv_hit("CVE-2024-1234", fixed: "2.31.0")
      File.write(overrides_path, <<~YAML)
        requests:
          advisories:
            CVE-2024-1234:
              range_state: affected
              upstream_fixed_in:
      YAML
      File.write(record_path, JSON.generate({
        "id"                => "BREW-requests-CVE-2024-1234",
        "upstream"          => ["CVE-2024-1234"],
        "affected"          => [{
          "package" => { "ecosystem" => "Homebrew", "name" => "requests" },
          "ranges"  => [{ "type" => "ECOSYSTEM", "events" => [{ "introduced" => "0" }] }],
        }],
        "database_specific" => {
          "source"            => "matched",
          "upstream_evidence" => reviewed_git_evidence,
        },
      }))
    end

    it "uses an affected override before transition detection in --new-history mode", :aggregate_failures do
      expect(FormulaVersions).not_to receive(:new)
      expect { cmd_for("requests", "--output", dir, "--new-history", "--overrides", overrides_path).run }
        .to output(/0 history walks/).to_stdout
      expect(affected.dig("ranges", 0, "events")).to eq [{ "introduced" => "0" }]
      expect(affected.fetch("ecosystem_specific")).to eq("fix" => nil, "range_state" => "affected")
    end
  end

  it "raises on an unreadable --repology file" do
    expect { cmd_for("requests", "--json", "--repology", "/nonexistent/repology.json").run }
      .to raise_error(Errno::ENOENT)
  end

  it "reports an OSV outage and finishes the emitter without raising", :aggregate_failures do
    allow(Homebrew::Vulns::OSV).to receive(:query_batch)
      .and_raise(Homebrew::Vulns::OSV::ApiError, "503")

    expect { cmd_for("requests", "--json").run }
      .to output("[]\n").to_stdout.and output(/OSV query failed: 503/).to_stderr
    expect(Homebrew.failed?).to be true
  end

  context "with --all and streams to --output" do
    before do
      requests
      core_tap = instance_double(CoreTap, installed?: true, name: "homebrew/core",
                                 formula_names: ["requests", "broken"])
      allow(CoreTap).to receive(:instance).and_return(core_tap)
      allow(Formulary).to receive(:factory).with("requests").and_return(requests)
      allow(Formulary).to receive(:factory).with("broken").and_raise(RuntimeError, "boom")
      stub_osv_hit("CVE-2024-1234", fixed: "2.28.1")
    end

    it "iterates every core formula", :aggregate_failures do
      dir = mktmpdir.to_s
      expect { described_class.new(["--all", "--output", dir, "--no-history"]).run }
        .to output(/1 records written/).to_stdout.and output(/Error loading formula 'broken': boom/).to_stderr
      expect(File).to exist(File.join(dir, "BREW-requests-CVE-2024-1234.json"))
    end
  end

  context "with --formula-list" do
    subject(:bulk_matcher) do
      stub_osv_hit("CVE-2024-1234", fixed: "2.28.1")
      matcher = Homebrew::Vulns::Match.new(bulk: true)
      allow(matcher).to receive(:reconcile_history).and_return(history_result(introduced: "2.20.0"))
      matcher
    end

    before do
      requests
      core_tap = instance_double(CoreTap, installed?: true, name: "homebrew/core",
                                 formula_names: ["requests", "unselected"])
      allow(CoreTap).to receive(:instance).and_return(core_tap)
      allow(Formulary).to receive(:factory).with("requests").and_return(requests)
      allow(Homebrew::Vulns::OSV).to receive(:query_batch).and_return([[], []])
    end

    def run_formula_list(contents, *extra_args, mode: "--reconcile-history")
      Dir.mktmpdir do |dir|
        list = File.join(dir, "formulae.txt")
        overrides = File.join(dir, "overrides.yml")
        File.write(list, contents)
        File.write(overrides, "{}\n")
        described_class.new(["--formula-list", list, mode, "--output", dir,
                             "--overrides", overrides, *extra_args]).run
      end
    end

    it "loads only listed core formulae once and keeps live Repology lookups disabled", :aggregate_failures do
      expect(Formulary).to receive(:factory).with("requests").once.and_return(requests)
      expect(Formulary).not_to receive(:factory).with("unselected")
      expect(Homebrew::Vulns::Repology).not_to receive(:lookup)
      run_formula_list("requests\nrequests\n")
    end

    it "leaves removed formulae unqueried", :aggregate_failures do
      expect(Homebrew::Vulns::OSV).not_to receive(:query_batch)
      expect { run_formula_list("removed\n") }.to output(%r{removed: no longer in homebrew/core}).to_stderr
    end

    it "does not expand an empty list to the whole tap" do
      expect(Homebrew::Vulns::OSV).not_to receive(:query_batch)
      run_formula_list("")
    end

    it "rejects named formulae alongside a list" do
      expect { run_formula_list("requests\n", "requests") }.to raise_error(UsageError, /does not take named/)
    end

    it "requires a history mode" do
      expect { described_class.new(["--formula-list", "/unused"]).run }
        .to raise_error(UsageError, /--formula-list.*--reconcile-history/)
    end

    it "rejects combining a list with --all" do
      expect { run_formula_list("requests\n", "--all") }.to raise_error(UsageError, /mutually exclusive/)
    end

    context "with --new-history" do
      it "does not expand an empty daily list to the whole tap" do
        expect(Homebrew::Vulns::OSV).not_to receive(:query_batch)
        run_formula_list("", mode: "--new-history")
      end
    end

    context "with --new-history and a list containing a duplicate and an unselected record" do
      subject(:command) { described_class.new(["--formula-list", list.to_s, "--new-history", "--output", dir.to_s]) }

      let(:dir) { mktmpdir }

      let(:list) { write_test_file(dir/"formulae.txt", "requests\nrequests\n") }

      let(:original) do
        JSON.generate({
          "id" => "BREW-unselected-CVE-2024-1234", "upstream" => ["CVE-2024-1234"],
          "affected" => [{ "package" => { "ecosystem" => "Homebrew", "name" => "unselected" } }]
        })
      end

      let!(:unselected) { write_test_file(dir/"BREW-unselected-CVE-2024-1234.json", original) }

      before do
        allow(Homebrew::Vulns::Match).to receive(:new).and_return(bulk_matcher)
        allow(Formulary).to receive(:factory).with("requests").and_return(requests)
      end

      it "limits lookup to the selected formula", :aggregate_failures do
        expect(Formulary).to receive(:factory).with("requests").once.and_return(requests)
        expect(Formulary).not_to receive(:factory).with("unselected")
        expect(Homebrew::Vulns::Repology).not_to receive(:lookup)
        command.run
      end

      it "uses bulk matching without overrides" do
        matcher = bulk_matcher
        expect(Homebrew::Vulns::Match).to receive(:new)
          .with(repology: nil, overrides: nil, bulk: true, strict_upstream: false)
          .and_return(matcher)
        command.run
      end

      it "writes only the selected formula" do
        command.run
        selected = JSON.parse(File.read(File.join(dir, "BREW-requests-CVE-2024-1234.json")))
        expect([selected.dig("affected", 0, "ranges", 0, "events"), File.read(unselected)])
          .to eq [[{ "introduced" => "2.20.0" }, { "fixed" => "2.28.1" }], original]
      end
    end
  end

  context "with a reconciliation shard" do
    let(:dir) { mktmpdir.to_s }

    it "counts only selected formulae in the unvisited summary" do
      %w[requests unrelated].each do |name|
        File.write(File.join(dir, "BREW-#{name}-CVE-1.json"), JSON.generate({
          "id" => "BREW-#{name}-CVE-1", "database_specific" => { "source" => "matched" },
          "affected" => [{ "package" => { "name" => name } }]
        }))
      end
      emitter = Homebrew::DevCmd::AdvisoryMatch::DirEmitter.new(dir, verbose: false, close_open_ranges: false,
                                                reconcile_history: true, formula_names: ["requests"])
      expect { emitter.finish }.to output(/1 matched records not revisited/).to_stdout
    end
  end

  it "rejects --all with --json" do
    expect { described_class.new(["--all", "--json"]) }.to raise_error(UsageError, /mutually exclusive/)
  end

  it "requires --output with --new-history" do
    expect { described_class.new(["requests", "--new-history"]) }
      .to raise_error(UsageError, /--new-history.*--output/)
  end

  it "rejects --new-history with --no-history" do
    expect { described_class.new(["requests", "--output", "out", "--new-history", "--no-history"]) }
      .to raise_error(UsageError, /mutually exclusive/)
  end

  context "with --index" do
    before do
      requests
      core_tap = instance_double(CoreTap, installed?: true, name: "homebrew/core", formula_names: ["requests"])
      allow(CoreTap).to receive(:instance).and_return(core_tap)
      allow(Formulary).to receive(:factory).with("requests").and_return(requests)
    end

    it "emits the formula-identity index" do
      output = capture_stdout { described_class.new(["--index"]).run }
      index = JSON.parse(output)
      expect([index.dig("requests", "git_repo"), index.dig("requests", "primary_package", "ecosystem")])
        .to eq(["https://github.com/psf/requests", "PyPI"])
    end

    it "reports a formula that cannot be loaded and indexes the others", :aggregate_failures do
      allow(CoreTap.instance).to receive(:formula_names).and_return(["broken", "requests"])
      allow(Formulary).to receive(:factory).with("broken").and_raise(RuntimeError, "boom")

      expect do
        index = JSON.parse(capture_stdout { described_class.new(["--index"]).run })
        expect(index.keys).to eq ["requests"]
      end.to output("Error: Error loading formula 'broken': boom\n").to_stderr
    end
  end

  context "with --rejected-candidates" do
    subject(:matcher) { Homebrew::Vulns::Match.new }

    let(:dir) { Dir.mktmpdir }

    let(:command) do
      cmd_for("requests", "--output", dir, history_option, "--rejected-candidates", rejected_path)
    end

    let(:stored) do
      hit = matcher.advisories_for(requests).fetch(0)
      JSON.parse(JSON.generate(matcher.to_brew_record(requests, hit, now: Time.utc(2020))))
    end

    def record_id = "BREW-requests-CVE-2024-1234"
    def record_path = File.join(dir, "#{record_id}.json")
    def rejected_path = File.join(dir, "rejected-candidates.txt")
    def history_option = "--new-history"

    before do
      stub_osv_hit("CVE-2024-1234", fixed: "2.28.1", aliases: ["GHSA-example"])
      allow(matcher).to receive(:reconcile_history).and_return(history_result)
      allow(Homebrew::Vulns::Match).to receive(:new).and_return(matcher)
      File.write(rejected_path, "#{record_id}\n")
    end

    after do
      FileUtils.remove_entry(dir)
    end

    it "reports a rejected new candidate without extra platform queries or history", :aggregate_failures do
      expect(matcher).not_to receive(:advisories_for)
      expect(matcher).not_to receive(:reconcile_history)

      output = capture_stdout { command.run }
      expect([File.exist?(record_path), output]).to match [
        false, a_string_matching(/1 rejected candidates skipped before history\n    #{record_id}\n/)
      ]
    end

    it "processes an existing rejected record exactly as without the flag" do
      stored["summary"] = "old summary"
      original = JSON.generate(stored)
      allow(Time).to receive(:now).and_return(Time.utc(2026))
      File.write(record_path, original)
      baseline_output = capture_stdout { cmd_for("requests", "--output", dir, "--new-history").run }
      baseline = File.read(record_path)
      File.write(record_path, original)

      output = capture_stdout { command.run }
      expect([File.read(record_path), output, JSON.parse(File.read(record_path))["summary"]])
        .to eq [baseline, baseline_output, "s"]
    end

    it "does not skip an existing record with no reviewed range", :aggregate_failures do
      stored.fetch("affected").fetch(0)["ranges"] = []
      File.write(record_path, JSON.generate(stored))
      expect(matcher).to receive(:reconcile_history).exactly(4).times.and_return(history_result)

      output = capture_stdout { command.run }
      expect([JSON.parse(File.read(record_path)).dig("affected", 0, "ranges", 0, "events"), output])
        .to match [[{ "introduced" => "2.27.0" }, { "fixed" => "2.28.1" }], a_string_matching(/4 history walks/)]
    end

    it "does not skip an existing unreviewed alias of a rejected canonical ID", :aggregate_failures do
      stored["id"] = "BREW-requests-GHSA-example"
      stored.fetch("affected").fetch(0)["ranges"] = []
      alias_path = File.join(dir, "#{stored.fetch("id")}.json")
      File.write(alias_path, JSON.generate(stored))
      expect(matcher).to receive(:reconcile_history).exactly(4).times.and_return(history_result)

      command.run
      expect(JSON.parse(File.read(alias_path)).dig("affected", 0, "ranges", 0, "events"))
        .to eq [{ "introduced" => "2.27.0" }, { "fixed" => "2.28.1" }]
    end

    it "does not treat a listed non-canonical alias as a rejected record ID", :aggregate_failures do
      File.write(rejected_path, "BREW-requests-GHSA-example\n")
      expect(matcher).to receive(:reconcile_history).exactly(4).times.and_return(history_result)

      command.run
      expect(JSON.parse(File.read(record_path)).fetch("id")).to eq record_id
    end

    it "strips comments and whitespace and ignores blank lines and duplicate IDs" do
      File.write(rejected_path,
                 " # comment\n\n\t#{record_id} \t # trailing comment\r\n #{record_id} # duplicate\n \t\n")
      expect { command.run }
        .to output(/1 rejected candidates skipped before history\n    #{record_id}\n\z/).to_stdout
    end

    it "matches record IDs case-sensitively and without prefix matching", :aggregate_failures do
      File.write(rejected_path, "#{record_id.downcase}\n#{record_id}-extra\n")
      expect(matcher).to receive(:reconcile_history).exactly(4).times.and_return(history_result)

      command.run
      expect(File.exist?(record_path)).to be true
    end

    it "keeps the part-1 output and four-platform walk when the flag is absent", :aggregate_failures do
      expect(matcher).to receive(:reconcile_history).exactly(4).times.and_return(history_result)

      output = capture_stdout { cmd_for("requests", "--output", dir, "--new-history").run }
      expect([JSON.parse(File.read(record_path)).dig("affected", 0, "ranges", 0, "events"), output])
        .to match [[{ "introduced" => "2.27.0" }, { "fixed" => "2.28.1" }], a_string_matching(/4 history walks/)]
      expect(output).not_to include("rejected candidates")
    end

    context "when the rejected hit comes first" do
      let(:walked) { [] }

      before do
        stub_osv_hit("CVE-2024-5678", fixed: "2.28.1")
        ids = %w[CVE-2024-1234 CVE-2024-5678]
        allow(Homebrew::Vulns::OSV).to receive(:query_batch).and_return([ids.map { |id| { "id" => id } }, []])

        allow(matcher).to receive(:reconcile_history) do |_, hit|
          walked << hit.canonical_id
          history_result
        end
      end

      it "keeps full history for an allowed candidate", :aggregate_failures do
        expect(matcher).to receive(:advisories_for).exactly(3).times.and_call_original

        command.run
        expect([Dir.glob(File.join(dir, "BREW-*.json")).map { |path| File.basename(path) }, walked])
          .to eq [["BREW-requests-CVE-2024-5678.json"], Array.new(4, "CVE-2024-5678")]
      end
    end

    context "when the rejected hit comes last" do
      let(:walked) { [] }

      before do
        stub_osv_hit("CVE-2024-5678", fixed: "2.28.1")
        ids = %w[CVE-2024-5678 CVE-2024-1234]
        allow(Homebrew::Vulns::OSV).to receive(:query_batch).and_return([ids.map { |id| { "id" => id } }, []])

        allow(matcher).to receive(:reconcile_history) do |_, hit|
          walked << hit.canonical_id
          history_result
        end
      end

      it "keeps full history for an allowed candidate", :aggregate_failures do
        expect(matcher).to receive(:advisories_for).exactly(3).times.and_call_original

        command.run
        expect([Dir.glob(File.join(dir, "BREW-*.json")).map { |path| File.basename(path) }, walked])
          .to eq [["BREW-requests-CVE-2024-5678.json"], Array.new(4, "CVE-2024-5678")]
      end
    end

    it "still reports malformed existing records during alias preparation", :aggregate_failures do
      File.write(record_path, "{")
      expect { command.run }.to output(/malformed alias/).to_stderr
      expect([Homebrew.failed?, File.read(record_path)]).to eq [true, "{"]
    end

    it "fails when the rejection file is missing" do
      File.unlink(rejected_path)
      expect { command.run }.to raise_error(Errno::ENOENT)
    end

    it "fails when the rejection file is unreadable" do
      allow(File).to receive(:foreach).with(rejected_path, chomp: true).and_raise(Errno::EACCES)
      expect { command.run }.to raise_error(Errno::EACCES)
    end

    it "requires an output directory" do
      expect { cmd_for("requests", "--rejected-candidates", rejected_path) }
        .to raise_error(UsageError, /--rejected-candidates.*--output/)
    end

    context "with --no-history" do
      def history_option = "--no-history"

      it "leaves unchecked authoring unchanged", :aggregate_failures do
        expect(matcher).not_to receive(:reconcile_history)
        command.run
        expect(File.exist?(record_path)).to be true
      end
    end

    context "with --reconcile-history" do
      let(:command) do
        overrides_path = File.join(dir, "overrides.yml")
        File.write(overrides_path, "{}")
        cmd_for("requests", "--output", dir, "--reconcile-history", "--overrides", overrides_path,
                "--rejected-candidates", rejected_path)
      end

      it "still reconciles an existing rejected record", :aggregate_failures do
        File.write(record_path, JSON.generate(stored))
        expect(matcher).to receive(:reconcile_history).exactly(4).times.and_return(history_result)

        command.run
        expect(JSON.parse(File.read(record_path)).dig("affected", 0, "ranges", 0, "events"))
          .to eq [{ "introduced" => "2.27.0" }, { "fixed" => "2.28.1" }]
      end
    end
  end

  def capture_stdout
    out = StringIO.new
    old = $stdout
    $stdout = out
    yield
    out.string
  ensure
    $stdout = old
  end
end
