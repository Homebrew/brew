# typed: strict
# frozen_string_literal: true

module Homebrew
  class Service
    # Returns a `String` plist.
    sig { returns(String) }
    def to_plist
      # command needs to be first because it initializes all other values
      base = {
        Label:            plist_name,
        ProgramArguments: command,
        RunAtLoad:        @run_at_load == true,
      }

      add_launch_options(base)
      {
        WorkingDirectory:  @working_dir,
        RootDirectory:     @root_dir,
        StandardInPath:    @input_path,
        StandardOutPath:   @log_path,
        StandardErrorPath: @error_log_path,
      }.each do |key, path|
        base[key] = File.expand_path(path) if path.present?
      end
      if (env_vars = effective_environment_variables).present?
        base[:EnvironmentVariables] = env_vars
      end

      if (keep_alive = launchd_keep_alive)
        base[:KeepAlive] = keep_alive
      end

      unless @sockets.empty?
        base[:Sockets] = {}
        @sockets.each do |name, info|
          base[:Sockets][name] = {
            SockNodeName:    info[:host],
            SockServiceName: info[:port],
            SockProtocol:    info[:type].upcase,
          }
        end
      end

      if !@cron.empty? && @run_type == RUN_TYPE_CRON
        base[:StartCalendarInterval] = @cron.reject { |_, value| value == "*" }
      end

      # Adding all session types has as the primary effect that if you initialise it through e.g. a Background session
      # and you later "physically" sign in to the owning account (Aqua session), things shouldn't flip out.
      # Also, we're not checking @process_type here because that is used to indicate process priority and not
      # necessarily if it should run in a specific session type. Like database services could run with ProcessType
      # Interactive so they have no resource limitations enforced upon them, but they aren't really interactive in the
      # general sense.
      base[:LimitLoadToSessionType] = %w[Aqua Background LoginWindow StandardIO System]

      require "plist"
      base.to_plist
    end

    private

    sig { params(base: T::Hash[Symbol, Object]).void }
    def add_launch_options(base)
      base[:LaunchOnlyOnce] = @launch_only_once if @launch_only_once == true
      base[:LegacyTimers] = @macos_legacy_timers if @macos_legacy_timers == true
      base[:ExitTimeOut] = @stop_timeout if @stop_timeout.present?
      base[:TimeOut] = @restart_delay if @restart_delay.present?
      base[:ThrottleInterval] = @throttle_interval if @throttle_interval.present?
      base[:ProcessType] = @process_type.to_s.capitalize if @process_type.present?
      base[:Nice] = @nice if @nice.present?
      base[:StartInterval] = @interval if @interval.present? && @run_type == RUN_TYPE_INTERVAL
    end

    sig { returns(T.nilable(T.any(T::Boolean, T::Hash[Symbol, Object]))) }
    def launchd_keep_alive
      return unless keep_alive?

      if (always = @keep_alive[:always].presence)
        always
      elsif @keep_alive.key?(:successful_exit)
        { SuccessfulExit: @keep_alive[:successful_exit] }
      elsif @keep_alive.key?(:crashed)
        { Crashed: @keep_alive[:crashed] }
      elsif @keep_alive.key?(:path) && @keep_alive[:path].present?
        { PathState: @keep_alive[:path].to_s }
      end
    end
  end
end
