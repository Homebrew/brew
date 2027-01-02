# typed: strict
# frozen_string_literal: true

require "system_command"

require "utils/fork"
require "timeout"

RSpec.describe Utils do
  # Stands in for the parent of a forked child, which sends the pipes to whoever connects to its socket.
  sig {
    type_parameters(:U).params(pipes: IO, _block: T.proc.returns(T.type_parameter(:U))).returns(T.type_parameter(:U))
  }
  def receive_from_parent(*pipes, &_block)
    server = Utils::UNIXServerExt.new("#{mktmpdir}/socket")
    ENV["HOMEBREW_ERROR_PIPE"] = server.path
    parent = Thread.new do
      server.wait_readable
      socket = server.accept_nonblock
      pipes.each { |pipe| socket.send_io(pipe) }
      socket.close
    end
    yield
  ensure
    parent&.join
    server&.close
  end

  describe Utils::ForkedChildChannel do
    it "writes requests to the error pipe and reads responses from the response pipe", :aggregate_failures do
      IO.pipe do |error_read, error_write|
        IO.pipe do |response_read, response_write|
          channel = described_class.new(error_write, response_read)
          channel.puts "privileged step"
          channel.flush
          response_write.puts "acknowledged"

          expect(error_read.gets).to eq("privileged step\n")
          expect(channel.gets).to eq("acknowledged\n")
        end
      end
    end

    it "closes both pipes and tolerates being closed again", :aggregate_failures do
      IO.pipe do |_error_read, error_write|
        IO.pipe do |response_read, _response_write|
          channel = described_class.new(error_write, response_read)
          channel.close

          expect([error_write.closed?, response_read.closed?]).to eq([true, true])
          expect { channel.close }.not_to raise_error
        end
      end
    end
  end

  describe "::forked_child_error_pipe" do
    it "receives the error pipe that the parent sends over its socket" do
      IO.pipe do |error_read, error_write|
        error_pipe = receive_from_parent(error_write) { described_class.forked_child_error_pipe }
        error_pipe.puts "child failed"
        error_pipe.close

        expect(error_read.gets).to eq("child failed\n")
      end
    end
  end

  describe "::forked_child_channel" do
    it "builds a channel from the pipes that the parent sends over its socket" do
      IO.pipe do |error_read, error_write|
        IO.pipe do |response_read, response_write|
          channel = receive_from_parent(error_write, response_read) { described_class.forked_child_channel }
          channel.puts "privileged step"
          channel.flush
          response_write.puts "acknowledged"

          expect([error_read.gets, channel.gets]).to eq(["privileged step\n", "acknowledged\n"])
          channel.close
        end
      end
    end
  end

  describe "::rewrite_child_error" do
    it "restores an interrupt raised in the child" do
      child_error = { "json_class" => "Interrupt", "m" => "", "b" => ["/some/file.rb:1:in 'block'"] }

      expect(described_class.rewrite_child_error(child_error)).to be_an_instance_of(Interrupt)
    end
  end

  describe "::child_error_hash" do
    it "preserves build error details" do
      error = BuildError.new(nil, "make", ["install"], { "PATH" => "/bin" })

      expect(described_class.child_error_hash(error)).to include(
        "cmd" => "make", "args" => ["install"], "env" => { "PATH" => "/bin" },
      )
    end

    it "serialises the class, message and backtrace that the parent reads back" do
      error = RuntimeError.new("child failed")
      error.set_backtrace ["/some/file.rb:1:in 'block'"]

      expect(described_class.child_error_hash(error)).to eq(
        "json_class" => "RuntimeError",
        "m"          => "child failed",
        "b"          => ["/some/file.rb:1:in 'block'"],
      )
    end
  end

  describe "::report_forked_child_error" do
    it "preserves a BuildError with Pathname commands and arguments" do
      error = BuildError.new(nil, Pathname("/bin/false"), ["arg1", 2, Pathname("arg 3"), :arg4], { "PATH" => "/bin" })
      error.set_backtrace ["/some/file.rb:1:in 'block'"]

      IO.pipe do |reader, writer|
        described_class.report_forked_child_error(writer, error)

        expect(described_class.rewrite_child_error(JSON.parse(reader.read))).to have_attributes(
          class:     BuildError,
          cmd:       "/bin/false",
          args:      ["arg1", "2", "arg 3", "arg4"],
          env:       { "PATH" => "/bin" },
          message:   error.message,
          backtrace: error.backtrace,
        )
      end
    end

    it "preserves a BuildError with a PATH in its environment" do
      error = BuildError.new(nil, "make", [], { "PATH" => PATH.new("/bin", "/usr/bin") })

      IO.pipe do |reader, writer|
        described_class.report_forked_child_error(writer, error)

        expect(described_class.rewrite_child_error(JSON.parse(reader.read)))
          .to have_attributes(class: BuildError, env: { "PATH" => "/bin:/usr/bin" })
      end
    end

    it "preserves an ErrorDuringExecution with a Pathname command" do
      error = ErrorDuringExecution.new([Pathname("/usr/bin/false"), "arg"], status: 1)

      IO.pipe do |reader, writer|
        described_class.report_forked_child_error(writer, error)

        expect(described_class.rewrite_child_error(JSON.parse(reader.read))).to have_attributes(
          class: ErrorDuringExecution,
          cmd:   ["/usr/bin/false", "arg"],
        )
      end
    end

    it "rejects error details that JSON cannot represent" do
      error = ErrorDuringExecution.new(["/usr/bin/false"], status: { "exitstatus" => 1, "finished" => Time.at(0) })

      IO.pipe do |_reader, writer|
        expect { described_class.report_forked_child_error(writer, error) }
          .to raise_error(JSON::GeneratorError, /Time/)
      end
    end

    it "does not raise when the parent has already closed its end of the pipe" do
      IO.pipe do |reader, writer|
        reader.close

        expect { described_class.report_forked_child_error(writer, RuntimeError.new("child failed")) }
          .not_to raise_error
      end
    end
  end

  describe "#safe_fork", :fork_coverage do
    context "with a child failure after disconnection" do
      sig { returns(NilClass) }
      subject(:disconnect) do
        handler = proc { |_message| raise Errno::EACCES, "/usr/local/bin/kubectl" }

        Timeout.timeout(10) do
          described_class.safe_fork(child_message_handler: handler) do
            exec RUBY_PATH.to_s, "-I", HOMEBREW_LIBRARY_PATH.to_s, "-rglobal", "-rutils/fork", "-e", <<~RUBY
              channel = Utils.forked_child_channel
              channel.puts "privileged step"
              channel.flush
              exit! 0 if channel.gets

              Utils.report_forked_child_error(channel, RuntimeError.new("parent step failed"))
              exit! 1
            RUBY
          end
        end
        nil
      rescue Errno::EACCES => e
        warn e.message
        nil
      end

      it "reports only the parent error" do
        expect { disconnect }.to output("Permission denied - /usr/local/bin/kubectl\n").to_stderr_from_any_process
      end
    end

    context "with an open child error pipe" do
      sig { returns(NilClass) }
      subject(:fork_with_open_pipe) do
        IO.pipe do |ready_read, ready_write|
          described_class.safe_fork(yield_parent: true) do |error_pipe|
            if error_pipe
              ready_read.close
              ready_write.puts "ready"
              ready_write.close
            else
              ready_write.close
              ready_read.gets
              raise "parent failed"
            end
          end
        end
        nil
      end

      it "preserves a parent failure" do
        expect { fork_with_open_pipe }.to raise_error(RuntimeError, "parent failed")
      end
    end

    context "with a child that the failing parent has already reaped" do
      sig { returns(NilClass) }
      subject(:fork_with_reaped_child) do
        IO.pipe do |pid_read, pid_write|
          described_class.safe_fork(yield_parent: true) do |error_pipe|
            if error_pipe
              pid_read.close
              pid_write.puts Process.pid
              pid_write.close
            else
              pid_write.close
              Process.waitpid(pid_read.gets.to_i)
              raise "parent failed"
            end
          end
        end
        nil
      end

      it "preserves the parent failure" do
        expect { fork_with_reaped_child }.to raise_error(RuntimeError, "parent failed")
      end
    end

    context "with messages from the forked child" do
      sig { returns(T::Array[String]) }
      let(:messages) do
        messages = []
        handler = proc do |message|
          messages << message.chomp
          "acknowledged"
        end

        described_class.safe_fork(child_message_handler: handler) do
          channel = described_class.forked_child_channel
          channel.puts "privileged step"
          channel.flush
          raise "parent did not acknowledge child message" if channel.gets != "acknowledged\n"

          channel.close
        end
        messages
      end

      it "responds to the messages" do
        expect(messages).to eq(["privileged step"])
      end
    end

    context "with a child waiting for a parent response" do
      sig { returns(NilClass) }
      subject(:interrupt_child) do
        Timeout.timeout(2) do
          handler = proc { |_message| raise Interrupt }
          described_class.safe_fork(child_message_handler: handler) do
            channel = described_class.forked_child_channel
            channel.puts "privileged step"
            channel.flush
            channel.gets
            channel.close
          end
        end
        nil
      end

      it "interrupts the child without deadlocking" do
        expect { interrupt_child }.to raise_error(Interrupt)
      end
    end

    context "with a failing parent message handler" do
      sig { returns(NilClass) }
      subject(:fork_child) do
        handler = proc do |message|
          pids << message.to_i
          raise "parent message handler failed"
        end
        described_class.safe_fork(child_message_handler: handler) do
          channel = described_class.forked_child_channel
          channel.puts Process.pid.to_s
          channel.flush
          channel.close
        end
        nil
      end

      sig { returns(T::Array[Integer]) }
      let!(:pids) { [] }

      it "reaps the child", :aggregate_failures do
        expect { fork_child }.to raise_error(RuntimeError, "parent message handler failed")
        pid = pids.first || raise("child did not send its process ID")
        expect { Process.waitpid(pid) }.to raise_error(Errno::ECHILD)
      end
    end

    it "lets the child read the Bootsnap cache without writing to it" do
      ENV.delete("HOMEBREW_NO_BOOTSNAP")

      expect do
        described_class.safe_fork do
          $stdout.puts ENV.key?("HOMEBREW_NO_BOOTSNAP"), ENV.key?("HOMEBREW_BOOTSNAP_READONLY")
          $stdout.flush
        end
      end.to output("false\ntrue\n").to_stdout_from_any_process
    end

    it "raises a RuntimeError on an error that isn't ErrorDuringExecution" do
      expect do
        described_class.safe_fork do
          raise "this is an exception in the child"
        end
      end.to raise_error(RuntimeError)
    end

    it "raises an ErrorDuringExecution on one in the child" do
      expect do
        described_class.safe_fork do
          SystemCommand.safe_system "/usr/bin/false"
        end
      end.to raise_error(ErrorDuringExecution)
    end
  end
end
