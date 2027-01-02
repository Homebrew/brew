# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/benchmark"

RSpec.describe Homebrew::DevCmd::Benchmark do
  it_behaves_like "parseable arguments"

  sig { params(path: Pathname, contents: String).returns(Pathname) }
  def write_executable(path, contents)
    path.write(contents)
    path.chmod(0755)
    path
  end

  context "with a stubbed hyperfine executable" do
    sig { returns(Pathname) }
    subject(:bin) { mktmpdir/"bin" }

    sig { returns(Pathname) }
    def directory = bin.parent

    sig { returns(Pathname) }
    let!(:formula_file) { setup_test_formula "testball" }

    before do
      bin.mkpath
      write_executable(HOMEBREW_PREFIX/"bin/brew", <<~SH)
        #!/bin/sh
        if [ "$1" = "--cache" ]; then
          printf '/tmp/testball-cache\n'
        fi
      SH
      write_executable(bin/"hyperfine", <<~SH)
        #!/bin/sh
        for argument in "$@"; do
          if [ "${previous:-}" = "--export-json" ]; then
            export_json=$argument
          fi
          previous=$argument
        done
        phase_output=$(printf '%s\n' "$export_json" | sed 's/hyperfine-/phases-/')
        printf '{"results":[{"mean":0.1}]}' > "$export_json"
        printf '{"events":[]}' > "$phase_output"
      SH
    end

    it "benchmarks a Formula", :aggregate_failures, :integration_test do
      directory.cd do
        expect { brew "benchmark", "--runs=1", formula_file, "PATH" => "#{bin}:#{ENV.fetch("PATH")}" }
          .to output(/Benchmark results.*Full results written/m).to_stdout.and be_a_success
      end
      expect(directory/"benchmark/results.json").to be_a_file
    end
  end

  context "with two benchmark runs" do
    sig { returns(Homebrew::DevCmd::Benchmark) }
    subject(:benchmark) { described_class.new(["--runs=2", *Array.new(100) { |index| "formula-#{index.succ}" }]) }

    sig { returns(T::Array[T::Array[T.any(String, Pathname)]]) }
    let(:hyperfine_calls) { [] }

    before do
      hyperfine = write_executable(mktmpdir/"hyperfine", "#!/bin/sh\n")
      success = instance_double(SystemCommand::Result, stdout: "")
      allow(benchmark).to receive_messages(which: hyperfine, system_command: success)
      allow(benchmark).to receive(:system_command!) do |executable, args:, **|
        if executable == hyperfine
          hyperfine_calls << args
          Pathname(args.fetch(args.index("--export-json") + 1))
            .write(JSON.generate("results" => [{ "summary" => { "time_wall_clock" => { "mean" => 0.25 } } }]))
          command = Shellwords.split(args.last)
          timings_path = command.grep(/^HOMEBREW_PHASE_TIMINGS=/).fetch(0).delete_prefix("HOMEBREW_PHASE_TIMINGS=")
          Pathname(timings_path).write(JSON.generate("events" => [{ "phase" => "startup", "duration" => 250_000 }]))
        elsif args.first(2) == ["--cache", "--formula"]
          paths = args.drop(2).map { |formula| "#{Dir.pwd}/#{formula}.tar.gz" }
          next instance_double(SystemCommand::Result, stdout: paths.join("\n"))
        end

        success
      end
    end

    it "runs hyperfine without warmup for each workload", :aggregate_failures do
      expect { mktmpdir.cd { benchmark.run } }
        .to output(/install\s+metadata cold\s+1\s+0\.250s\s+startup 250ms/).to_stdout
      expect(hyperfine_calls.length).to eq(32)
      expect(hyperfine_calls.map { |args| args.each_cons(2).to_a }).to all(include(["--warmup", "0"]))
    end

    it "rotates workloads and records hyperfine and phase timings" do
      directory = mktmpdir
      allow(benchmark).to receive_messages(ohai: nil, puts: nil)
      directory.cd { benchmark.run }

      samples = JSON.parse((directory/"benchmark/results.json").read).fetch("samples")
      expect([
        samples.each_slice(16).map { |iteration| iteration.first.fetch("workload") },
        samples.map { |sample| sample.fetch("batch_size") }.uniq,
        samples.map { |sample| "#{sample.fetch("operation")}:#{sample.fetch("workload")}" }.uniq.sort,
        samples.first.slice("wall_time_seconds", "phase_totals_microseconds"),
      ]).to match([
        %w[metadata_cold archive_cold],
        [1, 10, 50, 100],
        ["fetch:archive_cold", "fetch:archive_warm", "fetch:metadata_cold", "install:archive_cold",
         "install:archive_warm", "install:fully_warm", "install:metadata_cold"],
        {
          "wall_time_seconds"         => 0.25,
          "phase_totals_microseconds" => hash_including("startup" => 250_000, "link" => 0),
        },
      ])
    end
  end

  context "when `hyperfine` is missing" do
    sig { returns(Homebrew::DevCmd::Benchmark) }
    subject(:benchmark) { described_class.new(["testball"]) }

    before do
      ENV["HOMEBREW_PATH"] = mktmpdir.to_s
      allow(SystemCommand).to receive(:safe_system)
    end

    it "installs it with `brew install`", :aggregate_failures do
      expect(SystemCommand).to receive(:safe_system)
        .with(HOMEBREW_BREW_FILE, "install", "--formula", "hyperfine", env: an_instance_of(Hash))

      expect { benchmark.run }.to raise_error(RuntimeError)
    end

    it "fails when the install does not provide it" do
      expect { benchmark.run }
        .to raise_error(RuntimeError, "`#{HOMEBREW_PREFIX}/bin/hyperfine` is missing: try `brew link hyperfine`.")
    end
  end
end
