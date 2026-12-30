# typed: true
# frozen_string_literal: true

require "coverage"
require "json"

module Homebrew
  module TestIntegrationCoverage
    DIRECTORY_ENV = "HOMEBREW_INTEGRATION_COVERAGE_DIR"
    private_constant :DIRECTORY_ENV

    def self.prepare!
      require "fileutils"

      directory = File.join(
        SimpleCov.coverage_path,
        ".integration#{ENV.fetch("TEST_ENV_NUMBER", "")}",
      )
      FileUtils.rm_rf directory
      FileUtils.mkdir_p directory
      ENV[DIRECTORY_ENV] = directory
      Kernel.at_exit { store_results!(directory) }
      trace_forked_children!(directory)
    end

    # A forked child of the test process never reaches the `at_exit` handler that
    # stores its coverage, as it ends with `exec` or `exit!`.
    def self.trace_forked_children!(directory)
      @forked_child_directory = directory
      Process.singleton_class.prepend(ForkedChild)
      [Kernel, Process].each { |mod| mod.singleton_class.prepend(SaveBeforeLeaving) }
      # A bare `exec` or `exit!` is a private method of every object.
      Kernel.prepend(Module.new do
        include SaveBeforeLeaving

        # A `private` section would have to define these inherited methods again.
        private :exec, :exit! # rubocop:disable Style/AccessModifierDeclarations
      end)
    end

    module ForkedChild
      def _fork
        pid = super
        Homebrew::TestIntegrationCoverage.trace_forked_child! if pid.zero?
        pid
      end
    end

    module SaveBeforeLeaving
      def exec(...)
        Homebrew::TestIntegrationCoverage.dump_forked_child!
        super
      end

      def exit!(...)
        Homebrew::TestIntegrationCoverage.dump_forked_child!
        super
      end
    end

    # Reading the counters that a child inherited takes longer than most children
    # live and tracing costs about as much to switch on, so only trace the children of
    # examples tagged `:fork_coverage`.
    def self.trace_forked_child!
      return if @forked_child_coverage || !RSpec.current_example&.metadata&.key?(:fork_coverage)

      coverage = @forked_child_coverage = Hash.new { |files, path| files[path] = { lines: [] } }
      TracePoint.new(:line) do |trace|
        coverage[trace.path][:lines][trace.lineno - 1] = 1 if trace.lineno.positive?
      end.enable
    end

    def self.dump_forked_child!
      coverage = @forked_child_coverage
      return if coverage.nil?

      root = File.expand_path("../../..", __dir__)
      coverage = coverage.to_a.select do |path, _|
        path.start_with?("#{root}/") && !path.start_with?("#{root}/vendor/")
      end.to_h
      # Process IDs are reused, so they do not identify a child on their own.
      result_path = File.join(@forked_child_directory, [
        "fork", Process.pid, Process.clock_gettime(Process::CLOCK_MONOTONIC, :nanosecond), "json"
      ].join("."))
      File.write("#{result_path}.tmp", JSON.generate(coverage))
      File.rename("#{result_path}.tmp", result_path)
    end

    def self.start!
      Coverage.start(lines: true, branches: true)
      Kernel.at_exit { dump! }
    end

    def self.dump!
      return unless Coverage.running?

      directory = ENV.fetch(DIRECTORY_ENV)
      result_path = File.join(directory, "#{ENV.fetch("HOMEBREW_INTEGRATION_TEST")}.json")
      temporary_path = "#{result_path}.#{Process.pid}.tmp"
      File.write(temporary_path, JSON.generate(Coverage.result))
      File.rename(temporary_path, result_path)
    end

    def self.store_results!(directory)
      accumulator = SimpleCov::Combine::CoverageAccumulator.new
      Dir.glob(File.join(directory, "*.json")).each do |path|
        coverage = JSON.parse(File.read(path))
        coverage = SimpleCov::UselessResultsRemover.call(coverage)
        accumulator.absorb(coverage)
      end
      result = accumulator.result
      return if result.nil?

      command_name = "brew_i:#{Process.pid}:#{ENV.fetch("TEST_ENV_NUMBER", "")}"
      SimpleCov::ResultMerger.store_result(SimpleCov::Result.new(result, command_name:))
    ensure
      require "fileutils"

      FileUtils.rm_rf directory
      ENV.delete(DIRECTORY_ENV) if ENV[DIRECTORY_ENV] == directory
    end
  end
end

Homebrew::TestIntegrationCoverage.start! if ENV["HOMEBREW_INTEGRATION_TEST"]
