# typed: strict
# frozen_string_literal: true

module Utils
  sig { returns(IO) }
  def self.forked_child_error_pipe
    UNIXSocketExt.open(ENV.fetch("HOMEBREW_ERROR_PIPE")) do |socket|
      receive_forked_child_pipe(socket)
    end
  end

  sig { returns(ForkedChildChannel) }
  def self.forked_child_channel
    UNIXSocketExt.open(ENV.fetch("HOMEBREW_ERROR_PIPE")) do |socket|
      ForkedChildChannel.new(receive_forked_child_pipe(socket), receive_forked_child_pipe(socket))
    end
  end

  sig { params(socket: UNIXSocket).returns(IO) }
  private_class_method def self.receive_forked_child_pipe(socket)
    socket.recv_io.tap do |pipe|
      pipe.fcntl(Fcntl::F_SETFD, Fcntl::FD_CLOEXEC)
    end
  end

  sig { params(error: Exception).returns(T::Hash[String, T.untyped]) }
  def self.child_error_hash(error)
    # `rewrite_child_error` and `Cask::Artifact` read these keys back.
    error_hash = {
      "json_class" => error.class.name,
      "m"          => error.message,
      "b"          => error.backtrace,
    }
    case error
    when BuildError
      error_hash["cmd"] = error.cmd.to_s
      error_hash["args"] = error.args.map(&:to_s)
      error_hash["env"] = error.env
    when ErrorDuringExecution
      error_hash["cmd"] = error.cmd
      error_hash["status"] = if error.status.is_a?(Process::Status)
        {
          exitstatus: error.exitstatus,
          termsig:    error.termsig,
        }
      else
        error.status
      end
      error_hash["output"] = error.output
    end
    error_hash
  end

  sig { params(error_pipe: T.nilable(T.any(IO, ForkedChildChannel)), error: Exception).void }
  def self.report_forked_child_error(error_pipe, error)
    require "json"

    coder = JSON::Coder.new do |object|
      case object
      when Exception then child_error_hash(object)
      when Pathname then object.to_s
      else object
      end
    end

    error_pipe&.puts coder.dump(error)
    error_pipe&.close
  rescue Errno::EPIPE
    # The parent has already failed and closed its end of the pipe.
    nil
  end

  sig { params(child_error: T::Hash[String, T.untyped]).returns(Exception) }
  def self.rewrite_child_error(child_error)
    # The error class name comes from the forked child's serialised JSON.
    # rubocop:disable Sorbet/ConstantsFromStrings
    inner_class = Object.const_get(child_error["json_class"])
    # rubocop:enable Sorbet/ConstantsFromStrings
    error = if child_error["cmd"] && inner_class == ErrorDuringExecution
      ErrorDuringExecution.new(child_error["cmd"],
                               status: child_error["status"],
                               output: child_error["output"])
    elsif child_error["cmd"] && inner_class == BuildError
      # We fill `BuildError#formula` and `BuildError#options` in later,
      # when we rescue this in `FormulaInstaller#build`.
      BuildError.new(nil, child_error["cmd"], child_error["args"], child_error["env"])
    elsif inner_class == Interrupt
      Interrupt.new
    else
      # Everything other error in the child just becomes a RuntimeError.
      RuntimeError.new <<~EOS
        An exception occurred within a child process:
          #{inner_class}: #{child_error["m"]}
      EOS
    end

    error.set_backtrace child_error["b"]

    error
  end
end
