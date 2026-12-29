# typed: strict
# frozen_string_literal: true

require "system_command"

require "utils/fork"
require "timeout"

RSpec.describe Utils do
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
  end

  describe "#safe_fork" do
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
