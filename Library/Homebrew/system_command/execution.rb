# typed: strict
# frozen_string_literal: true

class SystemCommand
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
  def self.run(executable, args: [], sudo: false, sudo_as_root: false, env: {}, input: [], must_succeed: false,
               print_stdout: false, print_stderr: true, debug: nil, verbose: nil, secrets: [], chdir: nil,
               timeout: nil)
    # Only use sudo: nil for operations that can safely be retried.
    if sudo.nil?
      result = new(executable, args:, sudo: false, sudo_as_root: false, env:, input:, must_succeed: false,
                   print_stdout:, print_stderr: Homebrew::EnvConfig.no_sudo? ? print_stderr : false,
                   debug:, verbose:, secrets:, chdir:, timeout:).run!
      if result.success? || !sudo_available?
        result.assert_success! if must_succeed
        return result
      end
      sudo = true
    end

    new(executable, args:, sudo:, sudo_as_root:, env:, input:, must_succeed:, print_stdout:, print_stderr:, debug:,
        verbose:, secrets:, chdir:, timeout:).run!
  end

  # Check access once, when a command first needs sudo.
  sig { returns(T::Boolean) }
  def self.sudo_available?
    return false if Homebrew::EnvConfig.no_sudo?
    return true if ENV["HOMEBREW_SUDO_CHECKED"] == "1"

    ENV["HOMEBREW_NO_SUDO"] = "1" unless run("/bin/bash", args:         [HOMEBREW_LIBRARY_PATH/"utils/sudo.sh"],
                                                          print_stderr: false).success?
    ENV["HOMEBREW_SUDO_CHECKED"] = "1"
    !Homebrew::EnvConfig.no_sudo?
  end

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
  def self.run!(executable, args: [], sudo: false, sudo_as_root: false, env: {}, input: [], must_succeed: true,
                print_stdout: false, print_stderr: true, debug: nil, verbose: nil, secrets: [], chdir: nil,
                timeout: nil)
    run(executable, args:, sudo:, sudo_as_root:, env:, input:, must_succeed:, print_stdout:, print_stderr:,
        debug:, verbose:, secrets:, chdir:, timeout:)
  end

  # Run a command attached to the caller's standard streams and terminal,
  # raising if it fails. Unlike {SystemCommand.run!} nothing is captured, so
  # interactive programs such as editors and pagers work. Pass a built-up
  # array of arguments as `args:` rather than splatting it.
  sig {
    params(
      executable:      T.nilable(T.any(String, Pathname)),
      positional_args: T.nilable(T.any(String, Pathname)),
      args:            T::Array[T.nilable(T.any(String, Pathname))],
      env:             T::Hash[String, T.nilable(T.any(String, T::Boolean, PATH))],
      out:             T.nilable(Symbol),
    ).void
  }
  def self.safe_system(executable, *positional_args, args: [], env: {}, out: nil)
    raise ArgumentError, "Missing executable" if executable.nil?
    raise ArgumentError, "Invalid nil command argument" if positional_args.any?(&:nil?) || args.any?(&:nil?)

    args = positional_args.compact + args.compact
    if Context.current.verbose?
      command = "#{executable} #{args.join(" ")}".gsub(RUBY_PATH.to_s, "ruby")
                                                 .gsub($LOAD_PATH.join(File::PATH_SEPARATOR), "$LOAD_PATH")
      stream = if out == :err
        $stderr
      else
        $stdout
      end
      stream.puts Formatter.redact_secrets(command, secrets)
    end
    return if attached_success?(executable, args, env:, out:)

    raise ErrorDuringExecution.new([executable, *args], status: $CHILD_STATUS, secrets:)
  end

  # Run a command attached to the caller's standard input with its output
  # discarded, returning whether it succeeded. Pass a built-up array of
  # arguments as `args:` rather than splatting it.
  # Preserve the existing Formula DSL method name.
  # rubocop:disable Naming/PredicateMethod
  sig {
    params(
      executable:      T.nilable(T.any(String, Pathname)),
      positional_args: T.nilable(T.any(String, Pathname)),
      args:            T::Array[T.nilable(T.any(String, Pathname))],
      env:             T::Hash[String, T.nilable(T.any(String, T::Boolean, PATH))],
    ).returns(T::Boolean)
  }
  def self.quiet_system(executable, *positional_args, args: [], env: {})
    return false if executable.nil? || positional_args.any?(&:nil?) || args.any?(&:nil?)

    # Redirect output streams to `/dev/null` instead of closing as some programs
    # will fail to execute if they can't write to an open stream.
    attached_success?(executable, positional_args.compact + args.compact, env:, out: File::NULL, err: File::NULL)
  end
  # rubocop:enable Naming/PredicateMethod

  sig { returns(T::Array[String]) }
  private_class_method def self.secrets
    require "extend/ENV/sensitive"
    ENV.sensitive_environment.values
  end

  sig {
    params(
      executable: T.any(String, Pathname),
      args:       T::Array[T.any(String, Pathname)],
      env:        T::Hash[String, T.nilable(T.any(String, T::Boolean, PATH))],
      out:        T.nilable(T.any(String, Symbol)),
      err:        T.nilable(String),
    ).returns(T::Boolean)
  }
  private_class_method def self.attached_success?(executable, args, env:, out: nil, err: nil)
    # Like `system(3)`, keep the terminal's interrupt from raising in the parent
    # so a command that handles it, such as an editor, keeps running. Trapping
    # with a block rather than `IGNORE` leaves the child its default handler.
    old_sigint_handler = Signal.trap(:INT) { nil }
    old_sigquit_handler = Signal.trap(:QUIT) { nil }
    begin
      Kernel.system(env.transform_values { |value| value&.to_s }, executable.to_s, *args.map(&:to_s),
                    **{ out:, err: }.compact)
    ensure
      Signal.trap(:INT, old_sigint_handler)
      Signal.trap(:QUIT, old_sigquit_handler)
    end
    raise Interrupt if $CHILD_STATUS.termsig == Signal.list.fetch("INT") || $CHILD_STATUS.exitstatus == 130

    $CHILD_STATUS.success? || false
  end
end
