# typed: true
# frozen_string_literal: true

# Stands in for `brew prof --vernier`, which preloads `vernier/autorun` and then
# `prof/vernier_fork_guard`: forks, then replaces itself with `echo`, and reports
# what happened to the collector. The first argument is the collector's state:
# `running`, `paused` or `unloaded`.
$stdout.sync = true

unless ARGV.include?("unloaded")
  # Mirrors the interface of the module that `vernier/autorun` defines, without profiling.
  module Vernier
    module Autorun
      class Collector
        def stop = Autorun.events << "stopped"
      end

      class << self
        attr_accessor :collector

        def events = @events ||= []
      end

      def self.running? = !collector.nil?

      def self.start
        events << "started"
        self.collector = Collector.new
      end

      def self.stop
        self.collector = nil
        puts "profile written"
      end
    end
  end

  Vernier::Autorun.start if ARGV.include?("running")
end

# `exec` replaces the process without running `at_exit` handlers, so record
# coverage first. The guard keeps this method as the original `exec`.
module Kernel
  alias exec_without_coverage exec

  define_method(:exec) do |*args, **options|
    Homebrew::TestIntegrationCoverage.dump! if defined?(Homebrew::TestIntegrationCoverage)
    exec_without_coverage(*args, **options)
  end
end

require_relative "../../../../prof/vernier_fork_guard"

collector_events = lambda do
  next "Vernier is not loaded" unless defined?(Vernier)

  Vernier::Autorun.events.join(", ")
end
if (pid = fork)
  Process.wait(pid)
  puts "parent's collector: #{collector_events.call}"
  exec "echo", "replaced"
else
  puts "child's collector: #{collector_events.call}"
end
