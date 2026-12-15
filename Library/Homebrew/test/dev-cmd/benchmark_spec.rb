# typed: true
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

  sig { params(name: String).returns(Formula) }
  def benchmark_formula(name)
    formula(name) do
      T.bind(self, T.class_of(Formula))
      url "https://brew.sh/#{name}-1.0.tar.gz"
    end
  end

  it "benchmarks a Formula", :aggregate_failures, :integration_test do
    formula_file = setup_test_formula "testball"
    write_executable(HOMEBREW_PREFIX/"bin/brew", <<~SH)
      #!/bin/sh
      if [ "$1" = "--cache" ]; then
        printf '/tmp/testball-cache\n'
      fi
    SH
    bin = mktmpdir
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

    mktmpdir do |directory|
      directory.cd do
        expect do
          brew "benchmark", "--runs=1", formula_file,
               "PATH" => "#{bin}:#{ENV.fetch("PATH")}"
        end
          .to output(/Benchmark results.*Full results written/m).to_stdout
          .and be_a_success
      end
      expect(directory/"benchmark/results.json").to be_a_file
    end
  end

  it "rotates workloads and records hyperfine and phase timings", :aggregate_failures do
    directory = mktmpdir
    hyperfine = write_executable(mktmpdir/"hyperfine", "#!/bin/sh\n")
    formulae = Array.new(100) { |index| "formula-#{index.succ}" }
    benchmark = described_class.new(["--runs=2", *formulae])
    hyperfine_calls = []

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
        paths = args.drop(2).map { |formula| "#{directory}/#{formula}.tar.gz" }
        next instance_double(SystemCommand::Result, stdout: paths.join("\n"))
      end

      success
    end

    expect { directory.cd { benchmark.run } }
      .to output(/install\s+metadata cold\s+1\s+0\.250s\s+startup 250ms/).to_stdout

    samples = JSON.parse((directory/"benchmark/results.json").read).fetch("samples")
    expect([
      hyperfine_calls.length,
      hyperfine_calls.all? { |args| args.each_cons(2).include?(["--warmup", "0"]) },
      samples.each_slice(16).map { |iteration| iteration.first.fetch("workload") },
      samples.map { |sample| sample.fetch("batch_size") }.uniq,
      samples.map { |sample| "#{sample.fetch("operation")}:#{sample.fetch("workload")}" }.uniq.sort,
      samples.first.slice("wall_time_seconds", "phase_totals_microseconds"),
      samples.any? { |sample| sample.key?("first_install_seconds") },
    ]).to match([
      32,
      true,
      %w[metadata_cold archive_cold],
      [1, 10, 50, 100],
      ["fetch:archive_cold", "fetch:archive_warm", "fetch:metadata_cold", "install:archive_cold",
       "install:archive_warm", "install:fully_warm", "install:metadata_cold"],
      {
        "wall_time_seconds"         => 0.25,
        "phase_totals_microseconds" => hash_including("startup" => 250_000, "link" => 0),
      },
      false,
    ])
  end

  describe "multi-formula workloads" do
    let(:directory) { mktmpdir }
    let(:hyperfine) { write_executable(mktmpdir/"hyperfine", "#!/bin/sh\n") }
    let(:benchmark) { described_class.new(["--runs=1", "--multi-install", "first", "second"]) }
    let(:commands) { [] }

    before do
      first = benchmark_formula("first")
      second = benchmark_formula("second")
      stub_formula_loader(first, "first", call_original: true)
      stub_formula_loader(first, "homebrew/core/first")
      stub_formula_loader(second, "second")
      success = instance_double(SystemCommand::Result, stdout: "")
      allow(benchmark).to receive_messages(which: hyperfine, system_command: success)
      allow(benchmark).to receive(:system_command) do |_, args:, **|
        commands << args
        success
      end
      allow(benchmark).to receive(:system_command!) do |executable, args:, **|
        commands << args
        if executable == hyperfine
          Pathname(args.fetch(args.index("--export-json") + 1)).write('{"results":[{"mean":1.0}]}')
          command = Shellwords.split(args.last)
          timings_path = command.grep(/^HOMEBREW_PHASE_TIMINGS=/).fetch(0).delete_prefix("HOMEBREW_PHASE_TIMINGS=")
          events = if args.include?("install:fully_warm:2")
            []
          else
            [
              { "phase" => "install_finish", "start" => 600_000, "duration" => 100_000 },
              { "phase" => "install_finish", "start" => 400_000, "duration" => 100_000 },
            ]
          end
          Pathname(timings_path).write(JSON.generate("events" => events))
        end
        success
      end
    end

    it "records the first completion for multiple formulae" do
      directory.cd { benchmark.run }

      samples = JSON.parse((directory/"benchmark/results.json").read).fetch("samples")
      multi = samples.select { |sample| sample.fetch("operation") == "install" && sample.fetch("batch_size") == 2 }
      expect([
        commands.include?(["install", "--only-dependencies", "--formula", "first", "second"]),
        commands.include?(["uninstall", "--force", "--ignore-dependencies", "--formula", "first", "second"]),
        multi.map { |sample| [sample.fetch("workload"), sample.fetch("first_install_seconds")] }.sort,
        commands.any? { |command| Shellwords.split(command.last).last(4) == %w[install --formula first second] },
      ]).to eq([true, true, [
        ["archive_cold", 0.5], ["archive_warm", 0.5], ["fully_warm", nil], ["metadata_cold", 0.5]
      ], true])
    end

    context "with duplicate formula names" do
      let(:benchmark) do
        described_class.new(["--runs=1", "--multi-install", "first", "homebrew/core/first", "SECOND", "second"])
      end

      it "uses distinct formulae for setup, workloads, cleanup and results" do
        directory.cd { benchmark.run }

        report = JSON.parse((directory/"benchmark/results.json").read)
        multi = report.fetch("samples").select { |sample| sample.fetch("operation") == "install" }
        expect([
          report.fetch("formulae"),
          multi.map { |sample| sample.fetch("batch_size") }.uniq.sort,
          commands.include?(%w[list --versions --formula first second]),
          commands.include?(%w[install --only-dependencies --formula first second]),
          commands.include?(%w[uninstall --force --ignore-dependencies --formula first second]),
          commands.any? { |command| Shellwords.split(command.last).last(4) == %w[install --formula first second] },
        ]).to eq([%w[first second], [1, 2], true, true, true, true])
      end
    end
  end

  it "cleans all benchmark formulae if a multi-formula measurement fails", :aggregate_failures do
    first = benchmark_formula("first")
    second = benchmark_formula("second")
    stub_formula_loader(first, "first", call_original: true)
    stub_formula_loader(second, "second")
    hyperfine = write_executable(mktmpdir/"hyperfine", "#!/bin/sh\n")
    benchmark = described_class.new(["--runs=1", "--multi-install", "first", "second"])
    commands = []
    allow(benchmark).to receive_messages(
      which:          hyperfine,
      system_command: instance_double(SystemCommand::Result, stdout: ""),
    )
    allow(benchmark).to receive(:system_command!) do |executable, args:, **|
      raise "measurement failed" if executable == hyperfine

      commands << args
      instance_double(SystemCommand::Result, stdout: "")
    end

    expect { benchmark.run }.to raise_error("measurement failed")
    expect(commands.last).to eq(["uninstall", "--force", "--ignore-dependencies", "--formula", "first", "second"])
  end

  it "requires two distinct formulae for a multi-formula benchmark" do
    first = benchmark_formula("first")
    stub_formula_loader(first, "first", call_original: true)
    stub_formula_loader(first, "homebrew/core/first")
    benchmark = described_class.new(["--multi-install", "first", "homebrew/core/first"])

    expect { benchmark.run }.to raise_error(UsageError, /at least two distinct formulae/)
  end

  it "passes repeated arguments unchanged to hyperfine in exec mode", :aggregate_failures do
    hyperfine = write_executable(mktmpdir/"hyperfine", "#!/bin/sh\n")
    benchmark = described_class.new(["--exec", "--", "echo FIRST", "echo FIRST"])
    allow(benchmark).to receive(:which).and_return(hyperfine)

    expect(benchmark).to receive(:exec).with(hyperfine.to_s, "echo FIRST", "echo FIRST").and_raise(Interrupt)
    expect { benchmark.run }.to raise_error(Interrupt)
  end
end
