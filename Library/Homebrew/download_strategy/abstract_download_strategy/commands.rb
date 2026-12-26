# typed: strict
# frozen_string_literal: true

class AbstractDownloadStrategy
  sig { override.params(title: T.any(String, Exception), sput: T.anything).void }
  def ohai(title, *sput)
    super unless quiet?
  end

  private

  sig { params(args: T.anything).void }
  def puts(*args)
    super unless quiet?
  end

  sig {
    params(
      executable: T.any(String, Pathname),
      args:       T::Array[T.any(String, Integer, Float, Pathname)],
      chdir:      T.nilable(T.any(String, Pathname)),
    ).returns(SystemCommand::Result)
  }
  def silent_command(executable, args:, chdir: nil)
    system_command(executable, args:, env:, print_stderr: false, chdir:)
  end

  sig {
    params(
      executable: T.any(String, Pathname),
      args:       T::Array[T.any(String, Integer, Float, Pathname)],
      env:        T::Hash[String, T.nilable(T.any(String, T::Boolean, PATH))],
      input:      T.any(String, T::Array[String]),
      chdir:      T.nilable(T.any(String, Pathname)),
      timeout:    T.nilable(T.any(Integer, Float)),
    ).returns(SystemCommand::Result)
  }
  def command!(executable, args:, env: {}, input: [], chdir: nil, timeout: nil)
    system_command!(executable, args:, env: self.env.merge(env), input:, chdir:, timeout:, **command_output_options)
  end

  sig { returns({ print_stdout: T::Boolean, print_stderr: T::Boolean, verbose: T::Boolean }) }
  def command_output_options
    {
      print_stdout: !quiet?,
      print_stderr: !quiet?,
      verbose:      verbose? && !quiet?,
    }
  end

  sig { overridable.returns(T::Hash[String, String]) }
  def env
    {}
  end
end
