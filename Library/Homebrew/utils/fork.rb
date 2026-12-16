# typed: strict
# frozen_string_literal: true

require "fcntl"
require "utils/socket"
require "utils/forked_child"

module Utils
  # Bidirectional channel handed to a forked child whose parent passed
  # `child_message_handler` to `safe_fork`: request lines are written to the
  # error pipe and each response is read back from a second pipe.
  class ForkedChildChannel
    sig { params(error_pipe: IO, response_pipe: IO).void }
    def initialize(error_pipe, response_pipe)
      @error_pipe = error_pipe
      @response_pipe = response_pipe
    end

    sig { params(message: String).void }
    def puts(message)
      @error_pipe.puts message
    end

    sig { void }
    def flush
      @error_pipe.flush
    end

    sig { returns(T.nilable(String)) }
    def gets
      @response_pipe.gets
    end

    sig { void }
    def close
      @error_pipe.close unless @error_pipe.closed?
      @response_pipe.close unless @response_pipe.closed?
    end
  end

  # When using this function, remember to call `exec` as soon as reasonably possible.
  # This function does not protect against the pitfalls of what you can do pre-exec in a fork.
  # See `man fork` for more information.
  sig {
    params(directory: T.nilable(String), yield_parent: T::Boolean,
           child_message_handler: T.nilable(T.proc.params(message: String).returns(T.nilable(String))),
           _blk: T.proc.params(arg0: T.nilable(String)).void).void
  }
  def self.safe_fork(directory: nil, yield_parent: false, child_message_handler: nil, &_blk)
    block = proc do |tmpdir|
      UNIXServerExt.open("#{tmpdir}/socket") do |server|
        error_read, error_write = IO.pipe
        response_read = T.let(nil, T.nilable(IO))
        response_write = T.let(nil, T.nilable(IO))
        response_read, response_write = IO.pipe if child_message_handler

        pid = fork do
          # bootsnap doesn't like these forked processes
          ENV["HOMEBREW_NO_BOOTSNAP"] = "1"
          error_pipe = server.path
          ENV["HOMEBREW_ERROR_PIPE"] = error_pipe
          if child_message_handler
            ENV["HOMEBREW_CHILD_MESSAGE_CHANNEL"] = "1"
          else
            ENV.delete("HOMEBREW_CHILD_MESSAGE_CHANNEL")
          end
          server.close
          error_read.close
          response_write&.close
          error_write.fcntl(Fcntl::F_SETFD, Fcntl::FD_CLOEXEC)
          response_read&.fcntl(Fcntl::F_SETFD, Fcntl::FD_CLOEXEC)

          yield(error_pipe)
        # This could be any type of exception, so rescue them all.
        rescue Exception => e # rubocop:disable Lint/RescueException
          report_forked_child_error(error_write, e)

          exit!
        else
          exit!(true)
        end

        data = T.let(+"", String)
        reader = Thread.new do
          Thread.current.report_on_exception = false
          # Lines the handler answers are responded to on the response pipe;
          # anything else (e.g. a child error report) stays error data.
          error_read.each_line do |line|
            if child_message_handler && response_write && (response = child_message_handler.call(line))
              response_write.puts response
              response_write.flush
            else
              data << line
            end
          end
        end

        child_reaped = T.let(false, T::Boolean)
        begin
          yield(nil) if yield_parent

          begin
            socket = server.accept_nonblock
          rescue Errno::EAGAIN, Errno::EWOULDBLOCK, Errno::ECONNABORTED, Errno::EPROTO, Errno::EINTR
            retry unless Process.waitpid(pid, Process::WNOHANG)

            child_reaped = true
          else
            socket.send_io(error_write)
            socket.send_io(response_read) if response_read
            socket.close
          end
          error_write.close
          response_read&.close
          reader.value
          error_read.close
          response_write&.close
          unless socket.nil?
            Process.waitpid(pid)
            child_reaped = true
          end
        ensure
          # Stop the reader so closing its pipe cannot mask the original exception.
          reader.kill if $ERROR_INFO
          # Close the pipes before reaping: a child blocked waiting for a
          # response must see EOF and exit or `waitpid` would deadlock.
          [error_read, error_write, response_read, response_write].compact.each do |pipe|
            pipe.close unless pipe.closed?
          end
          begin
            Process.waitpid(pid) unless child_reaped
          rescue Errno::ECHILD
            nil
          end
          reader.join
        end

        # 130 is the exit status for a process interrupted via Ctrl-C.
        raise Interrupt if $CHILD_STATUS.exitstatus == 130
        raise Interrupt if $CHILD_STATUS.termsig == Signal.list["INT"]

        if data.present?
          error_hash = JSON.parse(data.lines.fetch(0))
          raise rewrite_child_error(error_hash)
        end

        raise ChildProcessError, $CHILD_STATUS unless $CHILD_STATUS.success?
      end
    end

    if directory
      block.call(directory)
    else
      Dir.mktmpdir("homebrew-fork", HOMEBREW_TEMP, &block)
    end
  end
end
