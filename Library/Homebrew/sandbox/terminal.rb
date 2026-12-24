# typed: strict
# frozen_string_literal: true

class Sandbox
  sig { returns(Integer) }
  def self.terminal_ioctl_request
    raise NotImplementedError, "Sandbox is not implemented for this OS."
  end

  # The terminal state to restore after a PTY passthrough. It cannot change
  # in the background while `brew` runs (each passthrough restores it), so
  # capture it once per process. `nil` when it cannot be captured.
  sig { returns(T.nilable(String)) }
  def self.tty_state
    @tty_state ||= Utils.popen_read("stty", "-g", in: :in).chomp
    @tty_state.presence
  end

  # Start sandbox in a pseudoterminal to prevent access of the parent terminal.
  sig { params(passthrough_stdin: T::Boolean, block: T.proc.params(controller: IO, worker: IO).void).void }
  def with_pty(passthrough_stdin:, &block)
    PTY.open do |controller, worker|
      # Set the PTY's window size to match the parent terminal.
      # Some formula tests are sensitive to the terminal size and fail if this is not set.
      winch = proc do |_sig|
        controller.winsize = if $stdout.tty?
          # We can only use IO#winsize if the IO object is a TTY.
          $stdout.winsize
        else
          # Otherwise, default to tput, if available.
          # This relies on ncurses rather than the system's ioctl.
          [Utils.popen_read("tput", "lines").to_i, Utils.popen_read("tput", "cols").to_i]
        end
      end
      if $stdin.tty? && passthrough_stdin
        # If stdin is a TTY, set it to a raw, passthrough mode while we
        # copy the input/output of the process spawned in the PTY, then
        # restore its original state afterwards. Keep `opost` set, unlike
        # `IO#raw`: clearing it stops LF -> CRLF translation for the whole
        # terminal, so anything written outside the PTY meanwhile (e.g.
        # our own `$stdout` when piped) renders staircased — and set the
        # mode in one `stty` call so there is no window where `opost` is
        # clear.
        begin
          # Ignore SIGTTOU as setting raw mode will hang if the process is in the background.
          old_ttou = trap(:TTOU, "IGNORE")
          tty_state = Sandbox.tty_state
          begin
            # `-echo` matches `IO#raw`; `stty raw` alone leaves echo on.
            Utils.popen_read("stty", "raw", "-echo", "opost", in: :in) if tty_state
            write_to_pty(controller, worker, winch, passthrough_stdin:, &block)
          ensure
            Utils.popen_read("stty", tty_state, in: :in) if tty_state
          end
        ensure
          trap(:TTOU, old_ttou)
        end
      else
        write_to_pty(controller, worker, winch, passthrough_stdin:, &block)
      end
    end
  end

  sig {
    params(command: T::Array[T.any(String, Pathname)], env: T::Hash[String, String],
           tmpdir: String, controller: IO, worker: IO)
      .void
  }
  def exec_in_pty(command, env, tmpdir, controller, worker)
    # Child side
    Process.setsid
    controller.close
    worker.ioctl(self.class.terminal_ioctl_request, 0) # Make this the controlling terminal.

    ensure_child_tty_available

    # Move into a non-denied directory before `exec` so subsequent
    # `getcwd(3)` calls (which walk every parent) never cross a
    # `deny_read_home` path inherited from the caller's CWD.
    Dir.chdir(tmpdir)

    worker.close_on_exec = true
    apply!
    # Map the terminal and inheritance descriptor into the sandboxed child.
    File.open(INHERITANCE_FILE) do |inheritance|
      exec(env, *command, INHERITANCE_FD => inheritance, in: worker, out: worker, err: worker)
    end
  end

  sig {
    params(controller: IO, worker: IO, winch: T.proc.params(signal: T.nilable(Integer)).void, passthrough_stdin: T::Boolean,
           _block: T.proc.params(controller: IO, worker: IO).void)
      .void
  }
  def write_to_pty(controller, worker, winch, passthrough_stdin:, &_block)
    # Don't hang if stdin is not able to be used - throw EIO instead.
    old_ttin = trap(:TTIN, "IGNORE")

    # Update the window size whenever the parent terminal's window size changes.
    old_winch = trap(:WINCH, &winch)
    winch.call(nil)

    if passthrough_stdin
      stdin_thread = Thread.new do
        IO.copy_stream($stdin, controller)
      rescue Errno::EIO
        # stdin is unavailable - move on.
      end
    end

    stdout_thread = Thread.new do
      copy_pty_output(controller)
    end

    yield controller, worker
  ensure
    stdin_thread&.kill
    stdout_thread&.kill
    trap(:TTIN, old_ttin)
    trap(:WINCH, old_winch)
  end

  sig { params(controller: IO).void }
  def copy_pty_output(controller)
    controller.each_char { |c| print(c) }
  rescue Errno::EIO
    # Linux marks a PTY as an I/O error when its peer closes, so treat this as EOF:
    # https://github.com/torvalds/linux/blob/master/drivers/tty/pty.c
  end
end
