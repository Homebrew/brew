# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class Benchmark
      private

      sig { params(scenario: Scenario, install_formula: String).void }
      def prepare(scenario, install_formula)
        if scenario.workload == "fully_warm"
          brew!(*command_args(scenario))
          return
        end

        remove_formula(install_formula)
        case scenario.workload
        when "metadata_cold"
          brew!("fetch", "--formula", *scenario.formulae)
          FileUtils.rm_rf HOMEBREW_CACHE/"api"
        when "archive_cold"
          # `brew --cache` resolves each formula through the API, so this warms the
          # metadata a preceding metadata-cold workload removed as well as naming
          # the archives to delete. Warming with `brew fetch` instead would download
          # every bottle in the batch twice.
          FileUtils.rm_f brew!("--cache", "--formula", *scenario.formulae).lines(chomp: true)
        when "archive_warm"
          brew!("fetch", "--formula", *scenario.formulae)
        end
      end

      sig {
        params(
          hyperfine:           Pathname,
          scenario:            Scenario,
          iteration:           Integer,
          sequence:            Integer,
          temporary_directory: Pathname,
        ).returns(Sample)
      }
      def measure(hyperfine, scenario, iteration, sequence, temporary_directory)
        hyperfine_output = temporary_directory/"hyperfine-#{sequence}.json"
        phase_output = temporary_directory/"phases-#{sequence}.json"
        system_command!(
          hyperfine,
          args:         [
            "--warmup", "0",
            "--runs", "1",
            "--export-json", hyperfine_output,
            "--command-name", "#{scenario.operation}:#{scenario.workload}:#{scenario.formulae.length}",
            Shellwords.join([
              "/usr/bin/env",
              *BENCHMARK_ENV.map { |key, value| "#{key}=#{value}" },
              "HOMEBREW_PHASE_TIMINGS=#{phase_output}",
              HOMEBREW_BREW_FILE.to_s,
              *command_args(scenario),
            ])
          ],
          print_stdout: true,
        )

        phase_totals = PHASES.to_h { |phase| [phase, 0] }
        JSON.parse(phase_output.read).fetch("events").each do |event|
          phase = event.fetch("phase")
          phase_totals[phase] = phase_totals.fetch(phase, 0) + event.fetch("duration")
        end
        result = JSON.parse(hyperfine_output.read).fetch("results").fetch(0)

        Sample.new(
          iteration:,
          operation:                 scenario.operation,
          workload:                  scenario.workload,
          batch_size:                scenario.formulae.length,
          wall_time_seconds:         result.dig("summary", "time_wall_clock", "mean") || result.fetch("mean"),
          phase_totals_microseconds: phase_totals,
        )
      end

      sig { params(scenario: Scenario).returns(T::Array[String]) }
      def command_args(scenario) = [scenario.operation, "--formula", *scenario.formulae]

      sig { params(args: String).returns(String) }
      def brew!(*args) = system_command!(HOMEBREW_BREW_FILE, args:, env: BENCHMARK_ENV, print_stderr: false).stdout

      sig { params(formula: String).void }
      def remove_formula(formula)
        brew!("uninstall", "--force", "--ignore-dependencies", "--formula", formula)
      end
    end
  end
end
