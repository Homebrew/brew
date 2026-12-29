# typed: strict
# frozen_string_literal: true

class Sandbox
  # Capture a non-interactive command without a PTY or process-wide signal handlers.
  sig {
    params(
      executable: T.any(String, Pathname), args: T::Array[T.any(String, Integer, Float, Pathname)],
      env: T::Hash[String, T.nilable(T.any(String, T::Boolean, PATH))], input: T.any(String, T::Array[String]),
      must_succeed: T::Boolean, print_stdout: T.any(T::Boolean, Symbol), print_stderr: T.any(T::Boolean, Symbol),
      debug: T.nilable(T::Boolean), verbose: T.nilable(T::Boolean), secrets: T.any(String, T::Array[String]),
      chdir: T.nilable(T.any(String, Pathname)), timeout: T.nilable(T.any(Integer, Float)),
      temporary_directory: Pathname
    ).returns(SystemCommand::Result)
  }
  def capture(executable, args: [], env: {}, input: [], must_succeed: true, print_stdout: false, print_stderr: true,
              debug: nil, verbose: nil, secrets: [], chdir: nil, timeout: nil, temporary_directory: HOMEBREW_TEMP)
    require "extend/ENV/sensitive"

    Dir.mktmpdir("homebrew-sandbox", temporary_directory) do |tmpdir|
      env = ENV.sensitive_environment
               .transform_values { nil }
               .merge("HOME" => tmpdir)
               .merge(env)
               .merge(sandbox_environment(tmpdir))
      sandbox_executable, *sandbox_args = sandbox_command([executable, *args.map(&:to_s)], tmpdir)
      raise "Missing sandbox command" unless sandbox_executable

      command = SystemCommand.new(sandbox_executable, args: sandbox_args, env:, input:, must_succeed:,
                                  print_stdout:, print_stderr:,
                                  debug:, verbose:, secrets:, chdir: chdir || tmpdir, timeout:)
      command.sandbox = self if apply_before_exec?
      File.open(INHERITANCE_FILE) do |inheritance|
        command.sandbox_inheritance = inheritance
        command.run!
      end
    end
  ensure
    cleanup_sandbox
  end

  # Only called in a forked child immediately before exec on Linux.
  sig { void }
  def apply!; end

  sig { returns(T::Boolean) }
  def apply_before_exec? = false

  sig { void }
  def cleanup_sandbox; end

  sig {
    params(
      args:                  T.any(String, Pathname),
      passthrough_stdin:     T::Boolean,
      child_message_handler: T.nilable(T.proc.params(message: String).returns(T.nilable(String))),
      retain_tmp:            T::Boolean,
      debug:                 T::Boolean,
    ).void
  }
  def run(*args, passthrough_stdin: true, child_message_handler: nil, retain_tmp: false, debug: false)
    Mktemp.new("sandbox", retain: retain_tmp, compact: true).run(chdir: false) do |staging|
      temporary = staging.tmpdir
      raise "Sandbox temporary directory is unexpectedly unset." if temporary.nil?

      tmpdir = temporary.to_s
      env = sandbox_environment(tmpdir)
      @start = T.let(Time.now, T.nilable(Time))

      begin
        command = sandbox_command(args, tmpdir)
        with_pty(passthrough_stdin:) do |controller, worker|
          Utils.safe_fork(directory: tmpdir, yield_parent: true, child_message_handler:) do |error_pipe|
            if error_pipe
              exec_in_pty(command, env, tmpdir, controller, worker)
            else
              # Parent side
              worker.close
            end
          end
        rescue ChildProcessError => e
          raise ErrorDuringExecution.new(command, status: e.status)
        end
      # Preserve temporary files for debugging, including interrupted commands.
      rescue StandardError, SignalException
        staging.retain! if debug
        @failed = true
        raise
      ensure
        record_sandbox_log
      end
    end
  ensure
    cleanup_sandbox
  end

  private

  # Home directories a build needs to write to, and so must also read;
  # overridden per-OS (e.g. the Xcode directories on macOS).
  sig { returns(T::Array[String]) }
  def home_write_paths = []

  sig { params(tmpdir: String).returns(T::Hash[String, String]) }
  def sandbox_environment(tmpdir)
    allow_read path: tmpdir, type: :subpath
    allow_write_path(tmpdir)
    allow_network path: tmpdir, type: :subpath
    { "HOMEBREW_TEMP" => tmpdir, "TMPDIR" => tmpdir, "TEMP" => tmpdir, "TMP" => tmpdir }
  end

  sig { params(_args: T::Array[T.any(String, Pathname)], _tmpdir: String).returns(T::Array[T.any(String, Pathname)]) }
  def sandbox_command(_args, _tmpdir)
    raise NotImplementedError, "Sandbox is not implemented for this OS."
  end

  sig { void }
  def ensure_child_tty_available; end

  sig { void }
  def record_sandbox_log; end
end
