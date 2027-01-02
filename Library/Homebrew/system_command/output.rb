# typed: strict
# frozen_string_literal: true

class SystemCommand
  private

  class ProcessTerminatedInterrupt < StandardError; end
  private_constant :ProcessTerminatedInterrupt

  sig { params(block: T.proc.params(type: Symbol, line: String).void).returns(Process::Status) }
  def each_output_line(&block)
    executable, *args = command
    options = {
      # Create a new process group so that we can send `SIGINT` from
      # parent to child rather than the child receiving `SIGINT` directly.
      pgroup: sudo? ? nil : true,
    }
    options[:chdir] = chdir if chdir

    raw_stdin, raw_stdout, raw_stderr, raw_wait_thr = exec3(env, executable, *args, **options)

    thread_context = Context.current
    thread_ready_queue = Queue.new
    thread_done_queue = Queue.new
    line_thread = Thread.new do
      # Ensure the new thread inherits the current context.
      Thread.current[:context] = thread_context

      Thread.handle_interrupt(ProcessTerminatedInterrupt => :never) do
        thread_ready_queue << true
        each_line_from [raw_stdout, raw_stderr], &block
      end
      thread_done_queue.pop
    rescue ProcessTerminatedInterrupt
      nil
    end

    input.each { raw_stdin.write(it) }
    raw_stdin.close_write

    end_time = Time.now + @timeout if @timeout
    if raw_wait_thr.join(Utils::Timer.remaining(end_time)).nil?
      # Signal the whole process group so a timed-out command and its descendants
      # cannot outlive brew. `sudo` children share our group, so signal them directly.
      target = sudo? ? raw_wait_thr.pid : -raw_wait_thr.pid
      begin
        Process.kill("TERM", target)
        # `kill(0)` raises `ESRCH` once every process in the group has exited
        # (`EPERM` on macOS while only unreaped zombies remain).
        50.times do
          Process.kill(0, target)
          sleep 0.1
        end
        Process.kill("KILL", target)
      rescue Errno::ESRCH, Errno::EPERM
        nil
      end
      raise Timeout::Error
    end

    raw_wait_thr.value
  rescue Interrupt
    interrupt_process(raw_wait_thr.pid) if raw_wait_thr && !sudo?
    raise Interrupt
  ensure
    raw_stdin&.close
    if line_thread
      thread_ready_queue.pop
      line_thread.raise ProcessTerminatedInterrupt.new
      thread_done_queue << true
      line_thread.join
    end
    raw_stdout&.close
    raw_stderr&.close
  end

  sig { params(pid: Integer).void }
  def interrupt_process(pid)
    # The forked child may not have created its process group before sandbox setup.
    [-pid, pid].each do |target|
      Process.kill("INT", target)
      break
    rescue Errno::ESRCH
      next
    end
  end

  sig { params(sources: T::Array[IO], _block: T.proc.params(type: Symbol, line: String).void).void }
  def each_line_from(sources, &_block)
    sources = {
      sources[0] => :stdout,
      sources[1] => :stderr,
    }
    readers = T.let({}, T::Hash[IO, ReadlineNonblock])

    pending_interrupt = T.let(false, T::Boolean)

    until pending_interrupt || sources.empty?
      readable_sources = T.let([], T::Array[IO])
      begin
        Thread.handle_interrupt(ProcessTerminatedInterrupt => :on_blocking) do
          selected = IO.select(sources.keys)
          raise IOError, "No readable output streams for #{command.first}" if selected.nil?

          readable_sources = selected.fetch(0)
        end
      rescue ProcessTerminatedInterrupt
        readable_sources = sources.keys
        pending_interrupt = true
      end

      readable_sources.each do |source|
        reader = readers[source] ||= ReadlineNonblock.new(source)
        loop do
          # A descendant can keep the pipe open after the command exits.
          line = reader.read(partial: pending_interrupt)
          yield(sources.fetch(source), line)
        end
      rescue EOFError
        source.close_read
        sources.delete(source)
      rescue IO::WaitReadable
        # We've got all the data that was ready, but the other end of the stream isn't finished yet
      end
    end

    sources.each_key(&:close_read)
  end
end
