# typed: strict
# frozen_string_literal: true

require "utils/output"
require "utils/shell"

require "on_system"
require "utils/path"
require "utils/service"

module Homebrew
  # The {Service} class implements the DSL methods used in a formula's
  # `service` block and stores related instance variables. Most of these methods
  # also return the related instance variable when no argument is provided.
  class Service
    extend Forwardable
    include OnSystem::MacOSAndLinux
    include Utils::Output::Mixin
    include Utils::Path

    RUN_TYPE_IMMEDIATE = :immediate
    RUN_TYPE_INTERVAL = :interval
    RUN_TYPE_CRON = :cron

    PROCESS_TYPE_BACKGROUND = :background
    PROCESS_TYPE_STANDARD = :standard
    PROCESS_TYPE_INTERACTIVE = :interactive
    PROCESS_TYPE_ADAPTIVE = :adaptive

    KEEP_ALIVE_KEYS = [:always, :successful_exit, :crashed, :path].freeze
    NICE_RANGE = T.let(-20..19, T::Range[Integer])
    SOCKET_STRING_REGEX = %r{^(?<type>[a-z]+)://(?<host>.+):(?<port>[0-9]+)$}i

    RunParam = T.type_alias { T.nilable(T.any(T::Array[T.any(String, Pathname)], String, Pathname)) }
    Sockets = T.type_alias { T::Hash[Symbol, { host: String, port: String, type: String }] }

    sig { returns(String) }
    attr_reader :plist_name, :service_name

    sig { params(formula: Formula, block: T.nilable(T.proc.bind(Homebrew::Service).void)).void }
    def initialize(formula, &block)
      @cron = T.let({}, T::Hash[Symbol, T.any(Integer, String)])
      @environment_variables = T.let({}, T::Hash[Symbol, String])
      @error_log_path = T.let(nil, T.nilable(String))
      @formula = formula
      @input_path = T.let(nil, T.nilable(String))
      @interval = T.let(nil, T.nilable(Integer))
      @keep_alive = T.let({}, T::Hash[Symbol, T.untyped])
      @launch_only_once = T.let(false, T::Boolean)
      @log_path = T.let(nil, T.nilable(String))
      @macos_legacy_timers = T.let(false, T::Boolean)
      @nice = T.let(nil, T.nilable(Integer))
      @plist_name = T.let(default_plist_name, String)
      @plist_name_explicitly_set = T.let(false, T::Boolean)
      @process_type = T.let(nil, T.nilable(Symbol))
      @require_root = T.let(false, T::Boolean)
      @restart_delay = T.let(nil, T.nilable(Integer))
      @throttle_interval = T.let(nil, T.nilable(Integer))
      @root_dir = T.let(nil, T.nilable(String))
      @run = T.let([], T::Array[String])
      @run_at_load = T.let(true, T::Boolean)
      @run_params = T.let(nil, T.any(RunParam, T::Hash[Symbol, RunParam]))
      @run_type = T.let(RUN_TYPE_IMMEDIATE, Symbol)
      @service_name = T.let(default_service_name, String)
      @service_name_explicitly_set = T.let(false, T::Boolean)
      @sockets = T.let({}, Sockets)
      @stop_timeout = T.let(nil, T.nilable(Integer))
      @working_dir = T.let(nil, T.nilable(String))
      instance_eval(&block) if block

      raise TypeError, "Service#nice: require_root true is required for negative nice values" if nice_requires_root?
    end

    sig { returns(T::Boolean) }
    def nice_requires_root?
      @nice&.negative? == true && !requires_root?
    end

    sig { returns(Formula) }
    def f
      @formula
    end

    # Returns a `Boolean` describing if a service is timed.
    sig { returns(T::Boolean) }
    def timed?
      @run_type == RUN_TYPE_CRON || @run_type == RUN_TYPE_INTERVAL
    end
  end

  require_relative "service/names"
  require_relative "service/command"
  require_relative "service/lifecycle"
  require_relative "service/schedule"
  require_relative "service/environment"
  require_relative "service/launchd"
  require_relative "service/systemd"
  require_relative "service/serialization"
end
