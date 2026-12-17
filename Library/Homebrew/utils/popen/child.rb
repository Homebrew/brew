# typed: strict
# frozen_string_literal: true

module Utils
  sig {
    type_parameters(:U)
      .params(
        args:    T::Array[T.nilable(T.any(Pathname, String, T::Hash[String, String]))],
        mode:    String,
        options: T::Hash[Symbol, T.nilable(T.any(Pathname, String, Symbol, T::Array[Symbol]))],
        _block:  T.nilable(T.proc.params(arg0: IO).returns(T.type_parameter(:U))),
      ).returns(T.any(T.type_parameter(:U), String))
  }
  def self.popen(args, mode, options = {}, &_block)
    # `brew prof --vernier` uses this to avoid inheriting Vernier's active
    # native collector state through `IO.popen("-")` fork paths.
    if ENV["HOMEBREW_SPAWN_SYSTEM"] == "1"
      options[:err] = [:child, :out] if options[:err] == :out
      options[:err] ||= File::NULL unless ENV["HOMEBREW_STDERR"]
      IO.popen(args, mode, options.merge(pgroup: true)) do |pipe|
        return pipe.read unless block_given?

        return yield pipe
      # Include Timeout's internal exception so IO.popen cannot block its delivery.
      rescue Exception # rubocop:disable Lint/RescueException
        terminate_popen_child(pipe)
        raise
      end
    end

    IO.popen("-", mode) do |pipe|
      if pipe
        return pipe.read unless block_given?

        yield pipe
      else
        options[:err] ||= File::NULL unless ENV["HOMEBREW_STDERR"]
        cmd = if args[0].is_a? Hash
          args[1]
        else
          args[0]
        end
        begin
          Process.setpgid(0, 0)
          exec(*args, options)
        rescue Errno::ENOENT
          $stderr.puts "brew: command not found: #{cmd}" if options[:err] != :close
          exit! 127
        rescue SystemCallError => e
          if options[:err] != :close
            require "utils"
            $stderr.puts "brew: exec failed (#{Utils.demodulize(e.class.name)}): #{cmd}"
          end
          exit! 1
        end
      end
    # Include Timeout's internal exception so IO.popen cannot block its delivery.
    rescue Exception # rubocop:disable Lint/RescueException
      terminate_popen_child(pipe) if pipe
      raise
    end
  end

  sig { params(pipe: IO).void }
  private_class_method def self.terminate_popen_child(pipe)
    return if pipe.closed?

    pid = pipe.pid
    # The forked child may not have set its group yet; exec'd or exited children already have.
    begin
      Process.setpgid(pid, pid)
    rescue Errno::EACCES, Errno::ESRCH
      nil
    end

    # IO.popen waits for the child before propagating exceptions, including timeouts.
    Process.kill("KILL", -pid)
  rescue Errno::ESRCH
    nil
  end
end
