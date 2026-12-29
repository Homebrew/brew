# typed: true
# frozen_string_literal: true

require "utils/popen"
require "timeout"
require "socket"

RSpec.describe Utils do
  describe "::popen" do
    shared_examples "interruptible popen" do
      context "with an interrupted process" do
        subject(:interrupted_command) do
          described_class.popen([RbConfig.ruby, "-rsocket", "-e", <<~RUBY, server.path], "r+") do
            fork do
              UNIXSocket.open(ARGV.fetch(0)) do |socket|
                $stdin.read
                socket.write("survived")
              end
            end
            Process.wait
          RUBY
            connections << server.accept
            raise error
          end
        end

        let(:error) { Timeout::ExitException.new("test expired") }

        let(:server) { UNIXServer.new((mktmpdir/"socket").to_s) }

        let(:connections) { [] }

        after do
          connections.each(&:close)
          server.close
        end

        it "kills the command and its descendants", :aggregate_failures do
          expect { interrupted_command }.to raise_error(error)
          expect([$CHILD_STATUS.termsig, connections.first&.read]).to eq([Signal.list.fetch("KILL"), ""])
        end
      end

      context "with a closed pipe" do
        subject(:close_pipe) do
          described_class.popen_read(RbConfig.ruby, "-e", "exit") do |pipe|
            pipe.close
            raise Interrupt
          end
        end

        it "preserves the exception" do
          expect { close_pipe }.to raise_error(Interrupt)
        end
      end

      context "with a process that has already been reaped" do
        subject(:reap_process) do
          described_class.popen([RbConfig.ruby, "-e", "exit"], "r") do |pipe|
            Process.wait(pipe.pid)
            raise Interrupt
          end
        end

        it "preserves the exception" do
          expect { reap_process }.to raise_error(Interrupt)
        end
      end

      context "with an active rescue clause" do
        before do
          raise "previous failure"
        rescue RuntimeError
          described_class.popen([RbConfig.ruby, "-e", '$stdout.sync = true; puts "ready"; $stdin.read'], "r+",
                                &:gets)
        end

        it "waits normally" do
          expect($CHILD_STATUS).to be_a_success
        end
      end
    end

    context "when forking" do
      before { ENV["HOMEBREW_SPAWN_SYSTEM"] = "0" }

      include_examples "interruptible popen"
    end

    context "when spawning" do
      before { ENV["HOMEBREW_SPAWN_SYSTEM"] = "1" }

      include_examples "interruptible popen"
    end

    # `IO.popen("-")` yields `nil` in the forked child. Nothing is forked or
    # replaced here, so the child's side runs in the test process.
    context "when it is the forked child and the command cannot be executed" do
      before do
        allow(IO).to receive(:popen).with("-", "r").and_yield(nil)
        allow(Process).to receive(:setpgid)
      end

      it "reports a missing command and exits with status 127", :aggregate_failures do
        allow(described_class).to receive(:exec).with("./nonexistent", { err: :out }).and_raise(Errno::ENOENT)
        expect(described_class).to receive(:exit!).with(127)

        expect { described_class.popen(["./nonexistent"], "r", { err: :out }) }
          .to output("brew: command not found: ./nonexistent\n").to_stderr
      end

      it "reports any other system error and exits with status 1", :aggregate_failures do
        allow(described_class).to receive(:exec).with("./nonexistent", { err: :out }).and_raise(Errno::EACCES)
        expect(described_class).to receive(:exit!).with(1)

        expect { described_class.popen(["./nonexistent"], "r", { err: :out }) }
          .to output("brew: exec failed (EACCES): ./nonexistent\n").to_stderr
      end
    end
  end

  describe "::popen_read" do
    it "reads the standard output of a given command" do
      expect([described_class.popen_read("sh", "-c", "echo success").chomp, $CHILD_STATUS])
        .to match(["success", be_a_success])
    end

    it "appends `args:` to the positional arguments" do
      expect(described_class.popen_read("sh", "-c", args: ["echo success"]).chomp).to eq("success")
    end

    it "can be given a block to manually read from the pipe", :aggregate_failures do
      expect(
        described_class.popen_read("sh", "-c", "echo success") do |pipe|
          pipe.read.chomp
        end,
      ).to eq("success")
      expect($CHILD_STATUS).to be_a_success
    end

    it "fails when the command does not exist" do
      expect([described_class.popen_read("./nonexistent", err: :out), $CHILD_STATUS])
        .to match(["brew: command not found: ./nonexistent\n", be_a_failure])
    end

    it "captures merged stderr when spawning instead of forking" do
      ENV["HOMEBREW_SPAWN_SYSTEM"] = "1"

      expect(described_class.popen_read("/bin/sh", "-c", "printf error >&2", err: :out)).to eq("error")
    end
  end

  describe "::popen_read_text" do
    it "returns output in the default external encoding" do
      output = described_class.popen_read_text("/usr/bin/printf", "café")

      expect([output, output.encoding, $CHILD_STATUS.success?]).to eq(["café", Encoding.default_external, true])
    end
  end

  describe "::popen_write" do
    let(:foo) { mktmpdir/"foo" }

    before { foo.write "Foo\n" }

    it "supports writing to a command's standard input" do
      described_class.popen_write("grep", "-q", "success") do |pipe|
        pipe.write "success\n"
      end
      expect($CHILD_STATUS).to be_a_success
    end

    it "appends `args:` to the positional arguments" do
      described_class.popen_write("grep", "-q", args: ["success"]) do |pipe|
        pipe.write "success\n"
      end
      expect($CHILD_STATUS).to be_a_success
    end

    it "returns the command's standard output before writing", :aggregate_failures do
      child_stdout = described_class.popen_write("cat", foo, "-") do |pipe|
        pipe.write "Bar\n"
      end
      expect($CHILD_STATUS).to be_a_success
      expect(child_stdout).to eq <<~EOS
        Foo
        Bar
      EOS
    end

    it "returns the command's standard output after writing", :aggregate_failures do
      child_stdout = described_class.popen_write("cat", "-", foo) do |pipe|
        pipe.write "Bar\n"
      end
      expect($CHILD_STATUS).to be_a_success
      expect(child_stdout).to eq <<~EOS
        Bar
        Foo
      EOS
    end

    it "supports interleaved writing between two reads", :aggregate_failures do
      child_stdout = described_class.popen_write("cat", foo, "-", foo) do |pipe|
        pipe.write "Bar\n"
      end
      expect($CHILD_STATUS).to be_a_success
      expect(child_stdout).to eq <<~EOS
        Foo
        Bar
        Foo
      EOS
    end
  end

  describe "::safe_popen_read" do
    it "does not raise an error if the command succeeds" do
      expect([described_class.safe_popen_read("sh", "-c", "true"), $CHILD_STATUS]).to match(["", be_a_success])
    end

    it "raises an error if the command fails", :aggregate_failures do
      expect { described_class.safe_popen_read("sh", "-c", "false") }.to raise_error(ErrorDuringExecution)
      expect($CHILD_STATUS).to be_a_failure
    end
  end

  describe "::safe_popen_write" do
    it "does not raise an error if the command succeeds", :aggregate_failures do
      expect do
        described_class.safe_popen_write("grep", "success") { |pipe| pipe.write "success\n" }
      end.not_to raise_error
      expect($CHILD_STATUS).to be_a_success
    end

    it "raises an error if the command fails", :aggregate_failures do
      expect do
        described_class.safe_popen_write("grep", "success") { |pipe| pipe.write "failure\n" }
      end.to raise_error(ErrorDuringExecution)
      expect($CHILD_STATUS).to be_a_failure
    end
  end
end
