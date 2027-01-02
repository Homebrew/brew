# typed: strict
# frozen_string_literal: true

class SystemCommand
  private

  sig {
    params(
      env:        T::Hash[String, T.nilable(T.any(String, T::Boolean, PATH))],
      executable: String,
      args:       String,
      options:    T.anything,
    ).returns([IO, IO, IO, Thread])
  }
  def exec3(env, executable, *args, **options)
    in_r, in_w = IO.pipe
    options[:in] = in_r
    in_w.sync = true

    out_r, out_w = IO.pipe
    options[:out] = out_w

    err_r, err_w = IO.pipe
    options[:err] = err_w

    exec_env = command_environment(env)
    if (inheritance = @sandbox_inheritance)
      options = options.merge(Sandbox::INHERITANCE_FD => inheritance)
    end

    # `Process.spawn` avoids running `malloc` in a `fork`ed child, which is not
    # fork-safe on macOS and can abort it. `fork` is kept as a fallback.
    pid = begin
      Process.spawn(exec_env, [executable, executable], *args, **options) unless @sandbox
    rescue SystemCallError
      nil
    end

    pid ||= fork do
      $stderr = err_w if @sandbox
      @sandbox&.apply!
      exec(exec_env, [executable, executable], *args, **options)
    # Never unwind into the parent's Ruby control flow after fork.
    rescue Exception => e # rubocop:disable Lint/RescueException
      err_w.puts(e.message)
      exit!(127)
    end
    wait_thr = Process.detach(pid)

    [in_w, out_r, err_r, wait_thr]
  rescue
    in_w&.close
    out_r&.close
    err_r&.close
    raise
  ensure
    in_r&.close
    out_w&.close
    err_w&.close
  end

  sig {
    params(env: T::Hash[String, T.nilable(T.any(T::Boolean, String, PATH))])
      .returns(T::Hash[String, T.nilable(String)])
  }
  def command_environment(env)
    env.transform_values { |value| value&.to_s }.merge({ "COLUMNS" => Tty.width.to_s })
  end
end
