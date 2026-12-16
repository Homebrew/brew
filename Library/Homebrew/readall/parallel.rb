# typed: strict
# frozen_string_literal: true

module Readall
  sig { params(ruby_files: T::Array[Pathname]).returns(T::Boolean) }
  def self.valid_ruby_syntax?(ruby_files)
    parallel_slices_valid?(ruby_files) do |files|
      failed = T.let(false, T::Boolean)
      files.each do |ruby_file|
        # As a side effect, print syntax errors/warnings to `$stderr`.
        failed = true if syntax_errors_or_warnings?(ruby_file)
      end
      !failed
    end
  end

  sig { params(filename: Pathname).returns(T::Boolean) }
  private_class_method def self.syntax_errors_or_warnings?(filename)
    # Compile in-process (much faster than spawning `ruby -c -w` per file),
    # buffering compile warnings so they can be filtered.
    error = T.let(nil, T.nilable(String))
    warnings = self.warning_buffer = []
    old_verbose = $VERBOSE
    $VERBOSE = true
    begin
      RubyVM::InstructionSequence.compile_file(filename.to_s)
    rescue ScriptError, ArgumentError => e
      error = "#{e.message.chomp}\n"
    ensure
      $VERBOSE = old_verbose
      self.warning_buffer = nil
    end

    # Ignore unnecessary warning about named capture conflicts.
    # See https://bugs.ruby-lang.org/issues/12359.
    messages = warnings.grep_v(/named capture conflicts a local variable/).join
    messages += error if error

    $stderr.print messages

    # Both syntax errors and syntax warnings count as failures.
    !messages.chomp.empty?
  end

  sig {
    type_parameters(:U).params(
      items:  T::Array[T.type_parameter(:U)],
      _block: T.proc.params(arg0: T::Array[T.type_parameter(:U)]).returns(T::Boolean),
    ).returns(T::Boolean)
  }
  private_class_method def self.parallel_slices_valid?(items, &_block)
    require "hardware"

    worker_count = [Hardware::CPU.cores, items.length / MIN_FILES_PER_WORKER].min
    return yield(items) if worker_count <= 1

    workers = items.each_slice((items.length.to_f / worker_count).ceil).map do |slice|
      reader, writer = IO.pipe
      stdout_file = Tempfile.new("readall-stdout")
      stderr_file = Tempfile.new("readall-stderr")
      pid = Process.fork do
        reader.close
        success = begin
          # Capture output so parallel workers cannot interleave lines.
          $stdout = stdout_file.to_io
          $stderr = stderr_file.to_io
          yield(slice)
        rescue Interrupt
          false
        # Report any worker exception as a validation failure.
        rescue Exception => e # rubocop:disable Lint/RescueException
          $stderr.puts e.full_message
          false
        ensure
          $stdout.flush
          $stderr.flush
        end
        writer.write(Marshal.dump(success))
        writer.close
        exit!(true)
      end
      writer.close
      [pid, reader, stdout_file, stderr_file]
    end

    success = T.let(true, T::Boolean)
    workers.each do |pid, reader, stdout_file, stderr_file|
      worker_success = begin
        # The data being loaded was written by our own forked child process.
        Marshal.load(reader) # rubocop:disable Security/MarshalLoad
      rescue EOFError
        nil
      end
      reader.close
      Process.wait(pid)

      [stdout_file, stderr_file].each(&:rewind)
      $stdout.print stdout_file.read
      $stderr.print stderr_file.read
      [stdout_file, stderr_file].each(&:close!)

      case worker_success
      when nil
        onoe "readall worker exited unexpectedly!"
        success = false
      when false
        success = false
      end
    end
    success
  end
end
