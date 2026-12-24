# typed: strict
# frozen_string_literal: true

require "abstract_command"
require "fileutils"
require "json"
require "shellwords"
require "system_command"
require "time"
require "tmpdir"

module Homebrew
  module DevCmd
    class Benchmark < AbstractCommand
      include SystemCommand::Mixin

      PHASES = %w[
        startup cli_parse command_load api_metadata_load formula_inflation dependency_resolution
        download_enqueue curl_headers curl_body checksum pour link
      ].freeze
      BENCHMARK_ENV = T.let({
        "HOMEBREW_NO_ANALYTICS"                  => "1",
        "HOMEBREW_NO_AUTO_UPDATE"                => "1",
        "HOMEBREW_NO_AUTOREMOVE"                 => "1",
        "HOMEBREW_NO_ENV_HINTS"                  => "1",
        "HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK" => "1",
        "HOMEBREW_NO_INSTALL_CLEANUP"            => "1",
      }.freeze, T::Hash[String, String])

      class Scenario < T::Struct
        const :operation, String
        const :workload, String
        const :formulae, T::Array[String]
      end

      class Sample < T::Struct
        const :iteration, Integer
        const :operation, String
        const :workload, String
        const :batch_size, Integer
        const :wall_time_seconds, Float
        const :phase_totals_microseconds, T::Hash[String, Integer]
      end

      cmd_args do
        description <<~EOS
          Benchmark this `brew` with `hyperfine`, installing `hyperfine` first if it is
          missing. Each of the metadata-cold, archive-cold, archive-warm and fully-warm
          `brew install` workloads is measured separately, as are the metadata-cold,
          archive-cold and archive-warm `brew fetch` workloads for each of 1, 10, 50 and
          100 <formula>e that are available: pass 100 <formula>e for full coverage and
          fewer for a shorter run.

          The first <formula> is used for the install workloads: its dependencies are
          installed once up front and left behind. All <formula>e must initially be
          uninstalled and the archive-cold workloads re-download every bottle in the
          batch. Mean wall times and `$HOMEBREW_PHASE_TIMINGS` phase totals are printed
          and written to `benchmark/results.json`.
        EOS
        switch "--exec",
               description: "Run `hyperfine` with the arguments given after `--` instead of " \
                            "Homebrew's own workloads, e.g. `brew benchmark --exec -- 'brew --version'`."
        flag "--runs=",
             description: "Number of repetitions of each workload. Defaults to 3."

        conflicts "--exec", "--runs"

        named_args :formula, min: 1
      end

      sig { override.void }
      def run
        # Resolve `hyperfine` before any workload is prepared: installing it later
        # would refill the API metadata a cold workload has just removed.
        hyperfine = which("hyperfine", ENV.fetch("HOMEBREW_PATH")) || (HOMEBREW_PREFIX/"bin/hyperfine")
        unless hyperfine.executable?
          ohai "Installing hyperfine..."
          SystemCommand.safe_system HOMEBREW_BREW_FILE, "install", "--formula", "hyperfine", env: BENCHMARK_ENV
          # An already-installed but unlinked `hyperfine` makes the install a no-op.
          raise "`#{hyperfine}` is missing: try `brew link hyperfine`." unless hyperfine.executable?
        end
        exec(hyperfine.to_s, *args.named) if args.exec?

        runs = args.runs || "3"
        raise UsageError, "`--runs` must be a positive integer." unless runs.match?(/\A[1-9]\d*\z/)

        formulae = args.named
        install_formula = formulae.fetch(0)
        installed = system_command(
          HOMEBREW_BREW_FILE,
          args:         ["list", "--versions", "--formula", *formulae],
          env:          BENCHMARK_ENV,
          print_stderr: false,
        ).stdout.lines(chomp: true)
        raise UsageError, "Formulae must be uninstalled: #{installed.join(", ")}" if installed.any?

        brew!("install", "--only-dependencies", "--formula", install_formula)

        scenarios = [
          *%w[metadata_cold archive_cold archive_warm fully_warm].map do |workload|
            Scenario.new(operation: "install", workload:, formulae: formulae.first(1))
          end,
          *%w[metadata_cold archive_cold archive_warm]
            .product([1, 10, 50, 100].select { |batch_size| batch_size <= formulae.length })
            .map do |workload, batch_size|
              Scenario.new(operation: "fetch", workload:, formulae: formulae.first(batch_size))
            end,
        ]
        samples = T.let([], T::Array[Sample])

        begin
          Dir.mktmpdir("brew-benchmark") do |temporary_directory|
            runs.to_i.times do |iteration|
              run = iteration + 1
              # Machines drift by tens of milliseconds over a run, so rotate rather
              # than repeat the order: every workload is then measured from several
              # positions instead of always the same one.
              scenarios.rotate(iteration).each do |scenario|
                workload_name = scenario.workload.tr("_", " ")
                ohai "#{workload_name} #{scenario.operation}",
                     "run #{run}, #{scenario.formulae.length} formulae"
                prepare(scenario, install_formula)
                samples << measure(hyperfine, scenario, run, samples.length + 1, Pathname(temporary_directory))
              end
            end
          end
        ensure
          remove_formula(install_formula)
        end

        output = Pathname("benchmark/results.json").expand_path
        output.dirname.mkpath
        report = JSON.pretty_generate({
          "schema_version" => 1,
          "generated_at"   => Time.now.utc.iso8601,
          "brew_version"   => HOMEBREW_VERSION,
          "runs"           => runs.to_i,
          "formulae"       => formulae,
          "phases"         => PHASES,
          "samples"        => samples.map(&:serialize),
        })
        output.write("#{report}\n")
        ohai "Benchmark results"
        puts "#{"operation".ljust(10)}#{"workload".ljust(15)}#{"batch".rjust(5)}#{"wall".rjust(10)}  slowest phases"
        samples.group_by { |sample| [sample.operation, sample.workload, sample.batch_size] }
               .each do |(operation, workload, batch_size), workload_samples|
          means = PHASES.union(workload_samples.flat_map { |sample| sample.phase_totals_microseconds.keys })
                        .to_h do |phase|
            [phase, workload_samples.sum { |sample| sample.phase_totals_microseconds.fetch(phase, 0) } /
              workload_samples.length]
          end
          slowest = means.reject { |_, total| total.zero? }
                         .max_by(3) { |_, total| total }
                         .map do |phase, total|
                           milliseconds = total / 1000
                           "#{phase} #{milliseconds}ms"
                         end
          wall = workload_samples.sum(&:wall_time_seconds) / workload_samples.length
          workload_column = workload.tr("_", " ").ljust(15)
          wall_column = format("%.3fs", wall).rjust(10)
          puts "#{operation.ljust(10)}#{workload_column}#{batch_size.to_s.rjust(5)}" \
               "#{wall_column}  #{slowest.join(", ")}"
        end
        ohai "Full results written to #{output}"
      end
    end

    require_relative "benchmark/workload"
  end
end
