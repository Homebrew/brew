# typed: strict
# frozen_string_literal: true

require_relative "phase_timings/instrumentation"

module Homebrew
  module PhaseTimings
    Event = T.type_alias { T::Hash[String, T.any(Integer, String)] }

    @command = T.let([], T::Array[String])
    @events = T.let([], T::Array[Event])
    @mutex = T.let(Thread::Mutex.new, Thread::Mutex)
    @output_path = T.let(nil, T.nilable(Pathname))
    @started_at = T.let(0.0, Float)

    sig {
      params(
        output_path: T.any(Pathname, String),
        started_at:  Float,
        command:     T::Array[String],
      ).void
    }
    def self.start!(output_path:, started_at:, command:)
      @output_path = Pathname(output_path)
      @started_at = started_at
      @command = command
      @mutex.synchronize { @events = [] }
      record("startup", started_at, monotonic_time)
    end

    sig {
      type_parameters(:U)
        .params(
          phase:  String,
          detail: T.nilable(String),
          _block: T.proc.returns(T.type_parameter(:U)),
        )
        .returns(T.type_parameter(:U))
    }
    def self.measure(phase, detail: nil, &_block)
      # Recording is opt-in via `$HOMEBREW_PHASE_TIMINGS`, so callers on the
      # startup path can measure unconditionally without paying for it.
      return yield if @output_path.nil?

      started_at = monotonic_time
      begin
        yield
      ensure
        record(phase, started_at, monotonic_time, detail:)
      end
    end

    sig { void }
    def self.write!
      output_path = @output_path
      return if output_path.nil?

      require "json"

      events = @mutex.synchronize { @events.sort_by { |event| event.fetch("start") } }
      output_path.dirname.mkpath
      report = JSON.pretty_generate({
        "schema_version" => 1,
        "time_unit"      => "microseconds",
        "command"        => @command,
        "events"         => events,
      })
      output_path.write("#{report}\n")
    end

    sig {
      params(
        phase:        String,
        started_at:   Float,
        completed_at: Float,
        detail:       T.nilable(String),
      ).void
    }
    private_class_method def self.record(phase, started_at, completed_at, detail: nil)
      event = {
        "phase"     => phase,
        "start"     => ((started_at - @started_at) * 1_000_000).round,
        "duration"  => ((completed_at - started_at) * 1_000_000).round,
        "thread_id" => Thread.current.object_id,
      }
      event["detail"] = detail if detail
      @mutex.synchronize { @events << event }
    end

    sig { returns(Float) }
    private_class_method def self.monotonic_time
      Process.clock_gettime(Process::CLOCK_MONOTONIC).to_f
    end
  end
end
