# typed: strict
# frozen_string_literal: true

require "English"
require "shellwords"
require "stringio"
require "timeout"

require "context"
require "readline_nonblock"
require "utils/timer"
require "utils/output"

# Class for running sub-processes and capturing their output and exit status.
#
# @api internal
class SystemCommand
  # Helper functions for calling {SystemCommand.run}.
  #
  # @api internal
  module Mixin
    sig { overridable.returns(T.nilable(Sandbox)) }
    def command_sandbox = nil

    # Run a fallible system command.
    #
    # @api internal
    sig {
      params(
        executable:   T.any(String, Pathname),
        args:         T::Array[T.any(String, Integer, Float, Pathname)],
        sudo:         T.nilable(T::Boolean),
        sudo_as_root: T::Boolean,
        env:          T::Hash[String, T.nilable(T.any(String, T::Boolean, PATH))],
        input:        T.any(String, T::Array[String]),
        must_succeed: T::Boolean,
        print_stdout: T.any(T::Boolean, Symbol),
        print_stderr: T.any(T::Boolean, Symbol),
        debug:        T.nilable(T::Boolean),
        verbose:      T.nilable(T::Boolean),
        secrets:      T.any(String, T::Array[String]),
        chdir:        T.nilable(T.any(String, Pathname)),
        timeout:      T.nilable(T.any(Integer, Float)),
      ).returns(SystemCommand::Result)
    }
    def system_command(executable, args: [], sudo: false, sudo_as_root: false, env: {}, input: [],
                       must_succeed: false, print_stdout: false, print_stderr: true, debug: nil, verbose: nil,
                       secrets: [], chdir: nil, timeout: nil)
      if (sandbox = command_sandbox)
        Kernel.raise ArgumentError, "Sandboxed commands cannot use sudo" if sudo || sudo_as_root

        return sandbox.capture(executable, args:, env:, input:, must_succeed:, print_stdout:, print_stderr:,
                               debug:, verbose:, secrets:, chdir:, timeout:)
      end

      SystemCommand.run(executable, args:, sudo:, sudo_as_root:, env:, input:, must_succeed:, print_stdout:,
                        print_stderr:, debug:, verbose:, secrets:, chdir:, timeout:)
    end

    # Run an infallible system command.
    #
    # @api internal
    sig {
      params(
        executable:   T.any(String, Pathname),
        args:         T::Array[T.any(String, Integer, Float, Pathname)],
        sudo:         T.nilable(T::Boolean),
        sudo_as_root: T::Boolean,
        env:          T::Hash[String, T.nilable(T.any(String, T::Boolean, PATH))],
        input:        T.any(String, T::Array[String]),
        print_stdout: T.any(T::Boolean, Symbol),
        print_stderr: T.any(T::Boolean, Symbol),
        debug:        T.nilable(T::Boolean),
        verbose:      T.nilable(T::Boolean),
        secrets:      T.any(String, T::Array[String]),
        chdir:        T.nilable(T.any(String, Pathname)),
        timeout:      T.nilable(T.any(Integer, Float)),
      ).returns(SystemCommand::Result)
    }
    def system_command!(executable, args: [], sudo: false, sudo_as_root: false, env: {}, input: [],
                        print_stdout: false, print_stderr: true, debug: nil, verbose: nil, secrets: [],
                        chdir: nil, timeout: nil)
      system_command(executable, args:, sudo:, sudo_as_root:, env:, input:, must_succeed: true, print_stdout:,
                     print_stderr:, debug:, verbose:, secrets:, chdir:, timeout:)
    end
  end

  # Positional command helpers used by the Formula DSL.
  module Helpers
    sig { params(executable: T.any(String, Pathname), args: T.any(String, Pathname)).void }
    def safe_system(executable, *args)
      SystemCommand.safe_system(executable, args:)
    end

    sig { params(executable: T.any(String, Pathname), args: T.any(String, Pathname)).returns(T::Boolean) }
    def quiet_system(executable, *args)
      SystemCommand.quiet_system(executable, args:)
    end
  end

  include Context

  sig { params(sandbox: T.nilable(Sandbox)).void }
  def sandbox=(sandbox)
    @sandbox = T.let(sandbox, T.nilable(Sandbox))
  end

  sig { params(sandbox_inheritance: IO).returns(IO) }
  attr_writer :sandbox_inheritance

  sig { returns(SystemCommand::Result) }
  def run!
    $stderr.puts Formatter.redact_secrets(command.shelljoin.gsub('\=', "="), @secrets) if verbose? && debug?

    output = T.let([], T::Array[[Symbol, String]])

    status = each_output_line do |type, line|
      case type
      when :stdout
        case @print_stdout
        when true
          $stdout << Formatter.redact_secrets(line, @secrets)
        when :debug
          $stderr << Formatter.redact_secrets(line, @secrets) if debug?
        end
        output << [:stdout, line]
      when :stderr
        case @print_stderr
        when true
          $stderr << Formatter.redact_secrets(line, @secrets)
        when :debug
          $stderr << Formatter.redact_secrets(line, @secrets) if debug?
        end
        output << [:stderr, line]
      end
    end

    result = Result.new(command, output, status, secrets: @secrets)
    result.assert_success! if @must_succeed
    result
  end

  sig {
    params(
      executable:   T.any(String, Pathname),
      args:         T::Array[T.any(String, Integer, Float, Pathname)],
      sudo:         T::Boolean,
      sudo_as_root: T::Boolean,
      env:          T::Hash[String, T.nilable(T.any(String, T::Boolean, PATH))],
      input:        T.any(String, T::Array[String]),
      must_succeed: T::Boolean,
      print_stdout: T.any(T::Boolean, Symbol),
      print_stderr: T.any(T::Boolean, Symbol),
      debug:        T.nilable(T::Boolean),
      verbose:      T.nilable(T::Boolean),
      secrets:      T.any(String, T::Array[String]),
      chdir:        T.nilable(T.any(String, Pathname)),
      timeout:      T.nilable(T.any(Integer, Float)),
    ).void
  }
  def initialize(executable, args: [], sudo: false, sudo_as_root: false, env: {}, input: [], must_succeed: false,
                 print_stdout: false, print_stderr: true, debug: nil, verbose: nil, secrets: [], chdir: nil,
                 timeout: nil)
    @expanded_args = T.let(nil, T.nilable(T::Array[String]))

    require "extend/ENV"
    @executable = executable
    @args = args

    raise ArgumentError, "`sudo_as_root` cannot be set if sudo is false" if !sudo && sudo_as_root

    if print_stdout.is_a?(Symbol) && print_stdout != :debug
      raise ArgumentError, "`print_stdout` is not a valid symbol"
    end
    if print_stderr.is_a?(Symbol) && print_stderr != :debug
      raise ArgumentError, "`print_stderr` is not a valid symbol"
    end

    @sudo = sudo
    @sudo_as_root = sudo_as_root
    env.each_key do |name|
      next if /^[\w&&\D]\w*$/.match?(name)

      raise ArgumentError, "Invalid variable name: #{name}"
    end
    @env = env
    @input = T.let(Array(input), T::Array[String])
    @must_succeed = must_succeed
    @print_stdout = print_stdout
    @print_stderr = print_stderr
    @debug = debug
    @verbose = verbose
    resolved_secrets = (Array(secrets) + ENV.sensitive_environment.values).uniq
    @secrets = T.let(resolved_secrets, T::Array[String])
    @chdir = chdir
    @timeout = timeout
    @sandbox_inheritance = T.let(nil, T.nilable(IO))
  end

  private

  sig { returns(T.any(Pathname, String)) }
  attr_reader :executable

  sig { returns(T::Array[T.any(String, Integer, Float, Pathname)]) }
  attr_reader :args

  sig { returns(T::Array[String]) }
  attr_reader :input

  sig { returns(T.nilable(T.any(String, Pathname))) }
  attr_reader :chdir

  sig { returns(T::Hash[String, T.nilable(T.any(String, T::Boolean, PATH))]) }
  attr_reader :env

  # Result containing the output and exit status of a finished sub-process.
  class Result
    include Context
    include Utils::Output::Mixin

    sig { returns(T::Array[String]) }
    attr_accessor :command

    sig { returns(Process::Status) }
    attr_accessor :status

    sig { returns(T.nilable(Integer)) }
    attr_accessor :exit_status

    sig {
      params(
        command: T::Array[String],
        output:  T::Array[[T.any(String, Symbol), String]],
        status:  Process::Status,
        secrets: T::Array[String],
      ).void
    }
    def initialize(command, output, status, secrets:)
      @stdout = T.let(nil, T.nilable(String))
      @stderr = T.let(nil, T.nilable(String))
      @merged_output = T.let(nil, T.nilable(String))

      @command       = command
      @output        = output
      @status        = status
      @exit_status   = T.let(status.exitstatus, T.nilable(Integer))
      @secrets       = secrets
    end

    sig { void }
    def assert_success!
      return if @status.success?

      raise ErrorDuringExecution.new(command, status: @status, output: @output, secrets: @secrets)
    end

    sig { returns(String) }
    def stdout
      @stdout ||= @output.select { |type,| type == :stdout }
                         .map { |_, line| line }
                         .join
    end

    sig { returns(String) }
    def stderr
      @stderr ||= @output.select { |type,| type == :stderr }
                         .map { |_, line| line }
                         .join
    end

    sig { returns(String) }
    def merged_output
      @merged_output ||= @output.map { |_, line| line }.join
    end

    sig { returns(T::Boolean) }
    def success?
      return false if @exit_status.nil?

      @exit_status.zero?
    end

    sig { returns([String, String, Process::Status]) }
    def to_ary
      [stdout, stderr, status]
    end
    alias to_a to_ary

    sig { returns(T.untyped) }
    def plist
      require "plist"
      return @plist if @plist

      output = stdout

      output = output.sub(/\A(.*?)(\s*<\?\s*xml)/m) do
        warn_plist_garbage(Regexp.last_match(1))
        Regexp.last_match(2)
      end

      output = output.sub(%r{(<\s*/\s*plist\s*>\s*)(.*?)\Z}m) do
        warn_plist_garbage(Regexp.last_match(2))
        Regexp.last_match(1)
      end
      resolved_plist = Plist.parse_xml(output, marshal: false)
      @plist = T.let(resolved_plist, T.untyped)
    end

    sig { params(garbage: T.nilable(String)).void }
    def warn_plist_garbage(garbage)
      return unless verbose?
      return unless garbage&.match?(/\S/)

      opoo "Received non-XML output from #{Formatter.identifier(command.first)}:"
      $stderr.puts garbage.strip
    end
    private :warn_plist_garbage
  end
end

require_relative "system_command/execution"
require_relative "system_command/arguments"
require_relative "system_command/output"
require_relative "system_command/process"
