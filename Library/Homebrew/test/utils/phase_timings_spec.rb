# typed: true
# frozen_string_literal: true

require "utils/phase_timings"
# `install!` must not load these while `::install!` examples have their classes replaced.
require "cleanup"
require "download_queue"
require "formula_installer"

RSpec.describe Homebrew::PhaseTimings do
  let(:output_path) { HOMEBREW_TEMP/"phase-timings.json" }

  after { output_path.unlink if output_path.exist? }

  def recorded_events
    described_class.write!
    JSON.parse(output_path.read).fetch("events")
  end

  it "writes machine-readable phase events", :aggregate_failures do
    described_class.start!(
      output_path:,
      started_at:  Process.clock_gettime(Process::CLOCK_MONOTONIC).to_f,
      command:     ["install", "foo"],
    )

    expect(described_class.measure("checksum", detail: "foo") { :result }).to eq(:result)
    described_class.write!

    timings = JSON.parse(output_path.read)
    expect(timings).to include(
      "schema_version" => 1,
      "time_unit"      => "microseconds",
      "command"        => ["install", "foo"],
    )
    expect(timings.fetch("events")).to include(
      hash_including(
        "phase"     => "checksum",
        "detail"    => "foo",
        "start"     => be_a(Integer),
        "duration"  => be_a(Integer),
        "thread_id" => be_a(Integer),
      ),
    )
  end

  describe "::install!" do
    # `install!` prepends to whichever classes these constants name and nothing undoes that,
    # so each one gets a stand-in that keeps the real class untouched for later examples.
    let(:instrumented_constants) do
      %w[
        AbstractDownloadStrategy AbstractFileDownloadStrategy Bottle Cask::Download Downloadable::VerificationCache
        FormulaInstaller Formulary Homebrew::API Homebrew::API::Internal Homebrew::CLI::NamedArgs Homebrew::Cleanup
        Homebrew::DownloadQueue Homebrew::Install Tab Utils::Curl
      ]
    end

    before do
      instrumented_constants.each { |name| stub_const(name, Module.new) }
      described_class.start!(
        output_path:,
        started_at:  Process.clock_gettime(Process::CLOCK_MONOTONIC).to_f,
        command:     ["install", "foo"],
      )
    end

    it "records the time spent loading the install path" do
      described_class.install!

      expect(recorded_events).to include(hash_including("phase" => "instrumentation"))
    end

    it "records calls to instance methods with the name of the receiver's formula", :aggregate_failures do
      installer_class = stub_const("FormulaInstaller", Class.new do
        def formula = Struct.new(:full_name).new("homebrew/core/testball")

        def pour = :poured
      end)
      described_class.install!

      expect(installer_class.new.pour).to eq(:poured)
      expect(recorded_events).to include(hash_including("phase" => "pour", "detail" => "homebrew/core/testball"))
    end

    it "passes arguments and blocks through to class methods and records the first argument", :aggregate_failures do
      formulary = stub_const("Formulary", Module.new do
        def self.factory(ref, spec:) = [ref, spec, yield]
      end)
      described_class.install!

      expect(formulary.factory("testball", spec: :stable) { :loaded }).to eq(["testball", :stable, :loaded])
      expect(recorded_events).to include(hash_including("phase" => "formula_inflation", "detail" => "testball"))
    end

    context "with private and protected methods" do
      let(:installer_class) do
        Class.new do
          def prelude = compute_dependencies

          def clean(other) = other.link

          protected

          def link = :linked

          private

          def compute_dependencies = :computed
        end
      end

      before do
        stub_const("FormulaInstaller", installer_class)
        described_class.install!
      end

      it "keeps their visibility", :aggregate_failures do
        installer = installer_class.new

        expect { installer.link }.to raise_error(NoMethodError, /protected method/)
        expect { installer.compute_dependencies }.to raise_error(NoMethodError, /private method/)
      end

      it "records the calls that public methods make to them", :aggregate_failures do
        installer = installer_class.new

        expect(installer.clean(installer_class.new)).to eq(:linked)
        expect(installer.prelude).to eq(:computed)
        expect(recorded_events.map { |event| event.fetch("phase") }).to include("link", "dependency_resolution")
      end
    end
  end

  describe "::detail_for" do
    it "uses the full name of the receiver's formula" do
      receiver = Struct.new(:formula).new(formula("testball", url: "https://brew.sh/testball-1.0.tar.gz"))

      expect(described_class.detail_for(receiver, ["ignored"])).to eq("testball")
    end

    it "uses the receiver's URL" do
      receiver = Struct.new(:url).new("https://brew.sh/testball-1.0.tar.gz")

      expect(described_class.detail_for(receiver, ["ignored"])).to eq("https://brew.sh/testball-1.0.tar.gz")
    end

    it "uses the download queue name of the first argument" do
      downloadable = Struct.new(:download_queue_name).new("testball (1.0)")

      expect(described_class.detail_for(Object.new, [downloadable])).to eq("testball (1.0)")
    end

    it "uses a first argument that names something", :aggregate_failures do
      expect(described_class.detail_for(Object.new, [:testball])).to eq("testball")
      expect(described_class.detail_for(Object.new, [Pathname("Formula/testball.rb")])).to eq("Formula/testball.rb")
    end

    it "is nil when nothing names what the call is for", :aggregate_failures do
      expect(described_class.detail_for(Object.new, [])).to be_nil
      expect(described_class.detail_for(Object.new, [1])).to be_nil
    end
  end
end
