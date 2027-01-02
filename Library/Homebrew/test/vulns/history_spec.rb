# typed: true
# frozen_string_literal: true

require "vulns/history"
require "vulns/match"

RSpec.describe Homebrew::Vulns::History do
  sig { returns(Homebrew::Vulns::History) }
  subject(:history) { described_class.new }

  sig { returns(Formula) }
  let(:requests) do
    formula("requests", url: "https://files.pythonhosted.org/packages/aa/bb/cc/requests-2.31.0.tar.gz")
  end
  let(:other) do
    formula("other", url: "https://example.test/other-1.0.tar.gz")
  end
  sig { returns(FormulaVersions) }
  let(:formula_versions) { instance_double(FormulaVersions) }

  before do
    allow(FormulaVersions).to receive(:new).and_return(formula_versions)
    allow(formula_versions).to receive(:load_error).and_return(nil)
  end

  it "returns :history_unavailable for a shallow tap" do
    allow(requests.tap!).to receive(:shallow?).and_return(true)

    expect(history.walk(requests) { :stop }).to eq :history_unavailable
  end

  it "returns :history_unavailable when the formula has no git history" do
    allow(formula_versions).to receive(:rev_list)

    expect(history.walk(requests) { :stop }).to eq :history_unavailable
  end

  it "returns :history_unavailable when a revision cannot be loaded" do
    allow(formula_versions).to receive(:rev_list).and_yield("r0", "Formula/r/requests.rb")
    allow(formula_versions).to receive(:formula_at_revision).and_return(nil)

    expect(history.walk(requests) { nil }).to eq :history_unavailable
  end

  context "with repeated load failures" do
    before do
      allow(formula_versions).to receive(:rev_list).and_yield("r0", "Formula/r/requests.rb")
      allow(formula_versions).to receive_messages(
        formula_at_revision: nil,
        load_error:          NoMethodError.new("missing DSL\nsource excerpt"),
      )
      2.times do
        [:arm, :intel].each do |arch|
          Homebrew::SimulateSystem.with(os: :linux, arch:) { history.walk(requests) { nil } }
        end
      end
    end

    it "deduplicates failures and retains each platform and the original error" do
      expect(history.load_failures.map do |failure|
        [failure.formula, failure.revision, failure.path, failure.platform, failure.error_class, failure.message]
      end).to eq [:arm, :intel].map { |arch|
        ["requests", "r0", "Formula/r/requests.rb", "linux/#{arch}", "NoMethodError", "missing DSL"]
      }
    end
  end

  it "does not report a proven absent path as a failed load" do
    allow(formula_versions).to receive(:rev_list).and_yield("r0", "Formula/r/requests.rb")
    allow(Utils).to receive(:popen_read).and_return("Formula/r/requests.rb\n")
    allow(formula_versions).to receive_messages(formula_at_revision: nil, path_absent_at_revision?: true)
    history.walk(requests, complete: true) { nil }

    expect(history.load_failures).to be_empty
  end

  context "with a failed Git absence check" do
    before do
      allow(formula_versions).to receive(:rev_list).and_yield("r0", "Formula/r/requests.rb")
      allow(Utils).to receive(:popen_read).and_return("Formula/r/requests.rb\n")
      allow(formula_versions).to receive(:formula_at_revision).and_return(nil)
    end

    it "reports a load failure" do
      allow(formula_versions).to receive(:path_absent_at_revision?)
        .and_raise(ErrorDuringExecution.new(["git"], status: 128))
      result = history.walk(requests, complete: true) { nil }

      expect([result,
              history.load_failures.map(&:error_class)]).to eq [:history_unavailable, ["ErrorDuringExecution"]]
    end
  end

  context "with three revisions" do
    before do
      allow(formula_versions).to receive(:rev_list).and_yield("r0", "Formula/r/requests.rb")
                                                   .and_yield("r1", "Formula/r/requests.rb")
                                                   .and_yield("r2", "Formula/r/requests.rb")
      allow(formula_versions).to receive(:formula_at_revision).and_yield(requests)
    end

    it "stops at the first result the block returns" do
      visited = []
      result = history.walk(requests) { |old| "2.31.0" if (visited << old).size == 2 }
      expect([result, visited.size]).to eq ["2.31.0", 2]
    end
  end

  it "returns nil after visiting every revision" do
    allow(formula_versions).to receive(:rev_list)
      .and_yield("r0", "Formula/r/requests.rb")
      .and_yield("r1", "Formula/r/requests.rb")
    allow(formula_versions).to receive(:formula_at_revision).and_yield(requests)

    expect(history.walk(requests) { nil }).to be_nil
  end

  it "reuses the rev-list for later walks of the same formula" do
    expect(formula_versions).to receive(:rev_list).once.and_yield("r0", "Formula/r/requests.rb")
    allow(formula_versions).to receive(:formula_at_revision).and_yield(requests)

    2.times { history.walk(requests) { nil } }
  end

  it "shares revision enumeration across platform views" do
    expect(formula_versions).to receive(:rev_list).once.and_yield("r0", "Formula/r/requests.rb")
    allow(formula_versions).to receive(:formula_at_revision).and_yield(requests)

    [[:sequoia, :arm], [:sequoia, :intel], [:linux, :arm], [:linux, :intel]].each do |os, arch|
      Homebrew::SimulateSystem.with(os:, arch:) { history.walk(requests) { nil } }
    end
  end

  context "with complete history" do
    let(:command_output) do
      receive(:popen_read).once.with(
        "git", "-C", requests.tap!.path.to_s, "diff-tree", "--root", "--no-commit-id",
        "--name-only", "--find-renames", "--diff-filter=AR", "-r", "r0", safe: true
      ).and_return("Formula/r/requests.rb\n")
    end

    before do
      allow(formula_versions).to receive(:rev_list).and_yield("r0", "Formula/r/requests.rb")
      allow(formula_versions).to receive(:formula_at_revision).and_yield(requests)
    end

    it "shares successful completeness checks across platform views" do
      expect(Utils).to command_output

      [[:sequoia, :arm], [:sequoia, :intel], [:linux, :arm], [:linux, :intel]].each do |os, arch|
        Homebrew::SimulateSystem.with(os:, arch:) { history.walk(requests, complete: true) { nil } }
      end
    end
  end

  context "with incomplete history" do
    let(:command_output) do
      receive(:popen_read).once.with(
        "git", "-C", requests.tap!.path.to_s, "diff-tree", "--root", "--no-commit-id",
        "--name-only", "--find-renames", "--diff-filter=AR", "-r", "r0", safe: true
      ).and_return("")
    end

    before { allow(formula_versions).to receive(:rev_list).and_yield("r0", "Formula/r/requests.rb") }

    it "keeps cached history unavailable on another platform", :aggregate_failures do
      expect(Utils).to command_output
      results = [:arm, :intel].map do |arch|
        Homebrew::SimulateSystem.with(os: :linux, arch:) { history.walk(requests, complete: true) { :stop } }
      end

      expect(results).to eq [:history_unavailable, :history_unavailable]
    end
  end

  it "checks a full tap only once across formulae" do
    allow(other).to receive(:tap).and_return(requests.tap!)
    expect(requests.tap!).to receive(:shallow?).once.and_return(false)
    allow(formula_versions).to receive(:rev_list).and_yield("r0", "Formula/r/requests.rb")
    allow(formula_versions).to receive(:formula_at_revision).and_yield(requests)

    [requests, other].each { |formula| history.walk(formula) { nil } }
  end

  it "keeps a cached shallow tap unavailable", :aggregate_failures do
    expect(requests.tap!).to receive(:shallow?).once.and_return(true)
    results = Array.new(2) { history.walk(requests) { :stop } }

    expect(results).to eq [:history_unavailable, :history_unavailable]
  end

  context "with multiple taps" do
    before do
      allow(requests.tap!).to receive(:shallow?).and_return(false)
      allow(other).to receive(:tap).and_return(instance_double(Tap, path: Pathname("/other-tap"), shallow?: true))
      allow(formula_versions).to receive(:rev_list).and_yield("r0", "Formula/r/requests.rb")
    end

    it "keeps shallow status separate for each tap" do
      allow(formula_versions).to receive(:formula_at_revision).and_yield(requests)
      history.walk(requests) { nil }

      expect(history.walk(other) { :stop }).to eq :history_unavailable
    end
  end

  it "rechecks shallow status in a new history instance" do
    allow(requests.tap!).to receive(:shallow?).and_return(false, true)
    allow(formula_versions).to receive(:rev_list).and_yield("r0", "Formula/r/requests.rb")
    allow(formula_versions).to receive(:formula_at_revision).and_yield(requests)
    history.walk(requests) { nil }

    expect(described_class.new.walk(requests) { :stop }).to eq :history_unavailable
  end

  context "for formulae in the same tap" do
    let(:other_versions) { instance_double(FormulaVersions) }

    before do
      allow(FormulaVersions).to receive(:new).with(other, simulated_target: true).and_return(other_versions)
      allow(formula_versions).to receive(:rev_list).and_yield("r0", "Formula/r/requests.rb")
      allow(formula_versions).to receive(:formula_at_revision).and_yield(requests)
    end

    it "keeps revision lists separate" do
      expect(other_versions).to receive(:rev_list).once.and_yield("r1", "Formula/o/other.rb")
      allow(other_versions).to receive(:formula_at_revision).and_yield(other)

      [requests, other].each { |formula| history.walk(formula) { nil } }
    end
  end

  context "without an addition or rename into the formula name" do
    before do
      allow(formula_versions).to receive(:rev_list).and_yield("r0", "Formula/r/requests.rb")
      allow(formula_versions).to receive(:formula_at_revision).and_yield(requests)
      allow(Utils).to receive(:popen_read).with(
        "git", "-C", requests.tap!.path.to_s, "diff-tree", "--root", "--no-commit-id",
        "--name-only", "--find-renames", "--diff-filter=AR", "-r", "r0", safe: true
      ).and_return("")
    end

    it "rejects history" do
      expect(history.walk(requests, complete: true) { nil }).to eq :history_unavailable
    end
  end

  context "with complete history ending at formula creation" do
    before do
      allow(formula_versions).to receive(:rev_list).and_yield("r0", "Formula/r/requests.rb")
      allow(formula_versions).to receive(:formula_at_revision).and_yield(requests)
      allow(Utils).to receive(:popen_read).with(
        "git", "-C", requests.tap!.path.to_s, "diff-tree", "--root", "--no-commit-id",
        "--name-only", "--find-renames", "--diff-filter=AR", "-r", "r0", safe: true
      ).and_return("Formula/r/requests.rb\n")
    end

    it "accepts the history" do
      expect(history.walk(requests, complete: true) { nil }).to be_nil
    end
  end

  it "does not reuse historical formula loads across platforms" do
    allow(formula_versions).to receive(:rev_list).and_yield("r0", "Formula/r/requests.rb")
    allow(formula_versions).to receive(:formula_at_revision).and_yield(requests)
    expect(FormulaVersions).to receive(:new).with(requests, simulated_target: true).twice.and_return(formula_versions)

    Homebrew::SimulateSystem.with(os: :linux, arch: :arm) { history.walk(requests) { nil } }
    Homebrew::SimulateSystem.with(os: :linux, arch: :intel) { history.walk(requests) { nil } }
  end

  it "does not share a revision across platforms when Git cannot read its source" do
    allow(formula_versions).to receive(:rev_list).and_yield("r0", "Formula/r/requests.rb")
    allow(formula_versions).to receive(:formula_at_revision).with("r0", "Formula/r/requests.rb").and_yield(requests)
    allow(Utils).to receive(:popen_read).and_raise(ErrorDuringExecution.new(["git"], status: 128))
    independent = []

    history.walk(requests, reuse_platforms: true) do |old|
      independent << history.platform_independent?(old)
      nil
    end

    expect(independent).to eq [false]
  end

  it "leaves history unavailable when Git cannot verify the formula's creation" do
    allow(formula_versions).to receive(:rev_list).and_yield("r0", "Formula/r/requests.rb")
    allow(Utils).to receive(:popen_read).and_raise(ErrorDuringExecution.new(["git"], status: 128))

    expect(history.walk(requests, complete: true) { nil }).to eq :history_unavailable
  end

  context "for a complete walk" do
    before do
      allow(formula_versions).to receive(:formula_at_revision).and_yield(requests)
      allow(Utils).to receive(:popen_read).and_return("Formula/r/requests.rb\n")
      allow(formula_versions).to receive(:rev_list).and_yield("r0", "Formula/r/requests.rb")
      history.walk(requests) { nil }
    end

    it "does not reuse a partial revision list" do
      expect(formula_versions).to receive(:rev_list).with("HEAD", all_history: true)
                                                    .and_yield("r0", "Formula/r/requests.rb")

      history.walk(requests, complete: true) { nil }
    end
  end

  def with_requests_repository
    allow(FormulaVersions).to receive(:new).and_call_original

    Dir.mktmpdir do |dir|
      repository = Pathname(dir)
      path = repository/"Formula/r/requests.rb"
      path.dirname.mkpath
      allow(requests).to receive(:tap_path).and_return(path)
      allow(requests.tap!).to receive(:path).and_return(repository)
      git = ["git", "-C", dir, "-c", "user.name=Test", "-c", "user.email=test@example.test",
             "-c", "commit.gpgSign=false", "-c", "core.hooksPath=/dev/null"]
      Utils.safe_popen_read(*git, "init", "--quiet")
      yield path, git
    end
  end

  def walk_versions
    visited = []

    result = history.walk(requests, complete: true) do |old|
      visited << old.pkg_version.to_s
      nil
    end
    [result, visited]
  end

  context "with a renamed formula" do
    let(:result) do
      with_requests_repository do |path, git|
        old_path = write_test_file(path.dirname.parent/"o/old-requests.rb", <<~RUBY)
          class OldRequests < Formula
            desc "A historical formula with an earlier name"
            homepage "https://example.test/requests"
            url "https://files.pythonhosted.org/packages/aa/bb/cc/requests-2.27.0.tar.gz"
            license "MIT"

            def install
              prefix.install "README"
            end
          end
        RUBY
        Utils.safe_popen_read(*git, "add", ".")
        Utils.safe_popen_read(*git, "commit", "--quiet", "-m", "Add old formula")
        path.write(old_path.read.sub("OldRequests", "Requests").sub("2.27.0", "2.28.0"))
        old_path.unlink
        Utils.safe_popen_read(*git, "add", ".")
        Utils.safe_popen_read(*git, "commit", "--quiet", "-m", "Rename formula")
        rename = Utils.safe_popen_read(*git, "diff-tree", "--no-commit-id", "--name-status",
                                       "--find-renames", "-r", "HEAD")
        path.atomic_write(path.read.sub("2.28.0", "2.31.0"))
        Utils.safe_popen_read(*git, "commit", "--quiet", "-am", "Update formula")
        [rename, walk_versions]
      end
    end

    it "starts the named lifetime at a rename without walking the old formula name", :aggregate_failures do
      rename, versions = result
      expect(rename).to match(%r{\AR\d+\tFormula/o/old-requests.rb\tFormula/r/requests.rb})
      expect(versions).to eq [nil, ["2.31.0", "2.28.0"]]
    end
  end

  context "with a deleted and restored formula" do
    let(:versions) do
      with_requests_repository do |path, git|
        path.write(<<~RUBY)
          class Requests < Formula
            url "https://files.pythonhosted.org/packages/aa/bb/cc/requests-2.27.0.tar.gz"
          end
        RUBY
        Utils.safe_popen_read(*git, "add", ".")
        Utils.safe_popen_read(*git, "commit", "--quiet", "-m", "Add formula")
        path.unlink
        Utils.safe_popen_read(*git, "commit", "--quiet", "-am", "Remove formula")
        path.write(<<~RUBY)
          class Requests < Formula
            url "https://files.pythonhosted.org/packages/aa/bb/cc/requests-2.31.0.tar.gz"
          end
        RUBY
        Utils.safe_popen_read(*git, "add", ".")
        Utils.safe_popen_read(*git, "commit", "--quiet", "-m", "Restore formula")
        walk_versions
      end
    end

    it "walks both lifetimes across deletion and re-addition" do
      expect(versions).to eq [nil, ["2.31.0", "2.27.0"]]
    end
  end

  it "does not skip an unreadable build whose path exists" do
    allow(formula_versions).to receive(:rev_list).and_yield("r0", "Formula/r/requests.rb")
    allow(Utils).to receive(:popen_read).and_return("Formula/r/requests.rb\n")
    allow(formula_versions).to receive_messages(formula_at_revision: nil, path_absent_at_revision?: false)

    expect(history.walk(requests, complete: true) { nil }).to eq :history_unavailable
  end

  context "with a failed tree lookup" do
    before do
      allow(formula_versions).to receive(:rev_list).and_yield("r0", "Formula/r/requests.rb")
      allow(Utils).to receive(:popen_read).and_return("Formula/r/requests.rb\n")
      allow(formula_versions).to receive(:formula_at_revision).and_return(nil)
    end

    it "does not treat the path as absent" do
      allow(formula_versions).to receive(:path_absent_at_revision?)
        .and_raise(ErrorDuringExecution.new(["git"], status: 128))

      expect(history.walk(requests, complete: true) { nil }).to eq :history_unavailable
    end
  end

  context "when Git cannot enumerate the complete revision list" do
    before do
      allow(FormulaVersions).to receive(:new).and_call_original

      dir = mktmpdir.to_s
      repository = Pathname(dir)
      allow(requests).to receive(:tap_path).and_return(repository/"Formula/requests.rb")
      allow(requests.tap!).to receive_messages(path: repository, shallow?: false)
      Utils.safe_popen_read("git", "-C", dir, "init", "--quiet")
    end

    it "leaves history unavailable" do
      expect(history.walk(requests, complete: true) { nil }).to eq :history_unavailable
    end
  end

  context "with platform reuse" do
    subject(:current_source) do
      <<~RUBY
        class Requests < Formula
          url "https://files.pythonhosted.org/packages/aa/bb/cc/requests-3.0.tar.gz"
        end
      RUBY
    end

    let(:old_source) { current_source.sub("requests-3.0", "requests-1.0") }

    def platforms = [[:tahoe, :arm], [:tahoe, :intel], [:linux, :arm], [:linux, :intel]]

    before do
      source_path = "Formula/r/requests.rb"
      allow(FormulaVersions).to receive(:new).and_call_original
      allow_any_instance_of(FormulaVersions).to receive(:rev_list)
        .and_yield("new", source_path)
        .and_yield("old", source_path)
      allow(Utils).to receive(:popen_read).and_call_original
      ["new", "old"].zip([current_source, old_source]).each do |revision, source|
        allow(Utils).to receive(:popen_read).with("git", "cat-file", "blob", "#{revision}:#{source_path}")
                                            .and_return(source)
        allow(Utils).to receive(:popen_read)
          .with("git", "-C", requests.tap!.path.to_s, "cat-file", "blob", "#{revision}:#{source_path}", safe: true)
          .and_return(source)
      end
      allow(Utils).to receive(:popen_read)
        .with("git", "-C", requests.tap!.path.to_s, "diff-tree", "--root", "--no-commit-id", "--name-only",
              "--find-renames", "--diff-filter=AR", "-r", "old", safe: true).and_return("#{source_path}\n")
    end

    def walk_platforms(reuse:)
      walker = described_class.new
      platforms.map do |os, arch|
        versions = []
        status = Homebrew::SimulateSystem.with(os:, arch:) do
          walker.walk(requests, complete: true, reuse_platforms: reuse) do |old|
            versions << [old.pkg_version.to_s, old.resources.map(&:name)]
            nil
          end
        end
        [status, versions]
      end
    end

    def reconciled_platforms(reuse:)
      matcher = Homebrew::Vulns::Match.new
      current = Formulary.from_contents("requests", requests.tap_path, current_source)
      vulnerability = Homebrew::Vulns::Vulnerability.new({
        "id" => "CVE-2024-1234", "affected" => [{
          "package" => { "ecosystem" => "PyPI", "name" => "certifi" },
          "ranges"  => [{ "type" => "ECOSYSTEM", "events" => [{ "introduced" => "0" }, { "fixed" => "2.0" }] }],
        }]
      })
      evidence = Homebrew::Vulns::Match::Evidence.new(
        strategy: :registry, ecosystem: "PyPI", name: "certifi", resource: "certifi",
        subject_version: "1.0", key: "pkg:pypi/certifi@1.0"
      )
      hit = Homebrew::Vulns::Match::Hit.new(vulnerability:, evidence: [evidence])
      results = platforms.map do |os, arch|
        Homebrew::SimulateSystem.with(os:, arch:) do
          matcher.reconcile_history(current, hit, reuse_platforms: reuse)
        end
      end
      combined = Homebrew::Vulns::Match::ReconciledHistory.combine(results)
      [combined.state, combined.events, combined.reasons]
    end

    context "with reusable revisions" do
      subject(:loads) { [] }

      before do
        allow(Formulary).to receive(:from_contents).and_wrap_original do |original, *args, **kwargs|
          loads << args
          original.call(*args, **kwargs)
        end
      end

      it "reuses independent revisions with identical observations and fewer formula loads" do
        full = walk_platforms(reuse: false)
        full_loads = loads.size
        loads.clear
        reused = walk_platforms(reuse: true)
        expect([reused, full_loads, loads.size]).to eq [full, 8, 2]
      end
    end

    context "when a removed resource was Linux-only" do
      let(:old_source) do
        current_source.sub("requests-3.0", "requests-1.0").sub("\nend", <<~RUBY)

            on_linux do
              resource "certifi" do
                url "https://files.pythonhosted.org/packages/aa/bb/cc/certifi-1.0.tar.gz"
              end
            end
          end
        RUBY
      end

      it "preserves the removed Linux resource's affected interval with reuse on and off", :aggregate_failures do
        full = reconciled_platforms(reuse: false)
        expect(Formulary).to receive(:from_contents).exactly(6).times.and_call_original
        reused = reconciled_platforms(reuse: true)

        expect([full, reused]).to eq Array.new(2) {
          [:range, [{ introduced: "1.0" }, { fixed: "3.0" }], []]
        }
      end

      it "reloads the dependent old revision without rereading its source", :aggregate_failures do
        expect(Utils).not_to receive(:popen_read).with("git", "cat-file", "blob", anything)
        expect(Formulary).to receive(:from_contents).exactly(5).times.and_call_original
        expect(walk_platforms(reuse: true)).to eq [
          [nil, [["3.0", []], ["1.0", []]]], [nil, [["3.0", []], ["1.0", []]]],
          [nil, [["3.0", []], ["1.0", ["certifi"]]]], [nil, [["3.0", []], ["1.0", ["certifi"]]]]
        ]
      end
    end

    context "when a removed resource was macOS-only" do
      let(:old_source) do
        current_source.sub("requests-3.0", "requests-1.0").sub("\nend", <<~RUBY)

            on_macos do
              resource "certifi" do
                url "https://files.pythonhosted.org/packages/aa/bb/cc/certifi-1.0.tar.gz"
              end
            end
          end
        RUBY
      end

      it "preserves the removed macOS resource's affected interval with reuse on and off", :aggregate_failures do
        full = reconciled_platforms(reuse: false)
        expect(Formulary).to receive(:from_contents).exactly(6).times.and_call_original
        reused = reconciled_platforms(reuse: true)

        expect([full, reused]).to eq Array.new(2) {
          [:range, [{ introduced: "1.0" }, { fixed: "3.0" }], []]
        }
      end

      it "retains the old macOS resource while reusing only the independent revision", :aggregate_failures do
        expect(Formulary).to receive(:from_contents).exactly(5).times.and_call_original
        expect(walk_platforms(reuse: true)).to eq [
          [nil, [["3.0", []], ["1.0", ["certifi"]]]], [nil, [["3.0", []], ["1.0", ["certifi"]]]],
          [nil, [["3.0", []], ["1.0", []]]], [nil, [["3.0", []], ["1.0", []]]]
        ]
      end
    end

    def historical_source
      current_source.sub("requests-3.0", "requests-1.0").sub("\nend", <<~RUBY)

          resource "certifi" do
            url "https://files.pythonhosted.org/packages/aa/bb/cc/certifi-1.0.tar.gz"
          end
        end
      RUBY
    end

    context "when every revision has literal metadata" do
      let(:old_source) { historical_source }

      it "loads the classified source without reading the same Git blob again", :aggregate_failures do
        expect(Utils).not_to receive(:popen_read).with("git", "cat-file", "blob", anything)

        expect(walk_platforms(reuse: true)).to eq Array.new(4) {
          [nil, [["3.0", []], ["1.0", ["certifi"]]]]
        }
      end
    end

    context "when every revision has literal metadata with a duplicated formula" do
      subject(:old_source) { historical_source }

      let(:proof) { [] }

      before do
        history.walk(requests, reuse_platforms: true) do |old|
          proof.replace([history.platform_independent?(old), history.platform_independent?(old.dup)])
          :stop
        end
      end

      it "does not transfer the independence proof to an equal formula object" do
        expect(proof).to eq [true, false]
      end
    end

    context "when every revision has literal metadata with reusable platform observations" do
      subject(:old_source) { historical_source }

      let(:observations) { [] }

      def interval = [:range, [{ introduced: "1.0" }, { fixed: "3.0" }], []]

      before do
        allow_any_instance_of(Homebrew::Vulns::Match).to receive(:reconciliation_observation)
          .and_wrap_original do |original, *args|
            observations << args
            original.call(*args)
          end
      end

      it "preserves the complete reconciled interval while loading each revision once", :aggregate_failures do
        full = reconciled_platforms(reuse: false)
        full_observations = observations.size
        expect(Formulary).to receive(:from_contents).exactly(3).times.and_call_original
        reused = reconciled_platforms(reuse: true)
        expect([full, reused, full_observations,
                observations.size - full_observations]).to eq [interval, interval, 12, 6]
      end
    end
  end
end
