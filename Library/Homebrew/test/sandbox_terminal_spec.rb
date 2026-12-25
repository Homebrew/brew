# typed: strict
# frozen_string_literal: true

require "sandbox"

RSpec.describe Sandbox do
  it "captures the state of standard input's terminal" do
    PTY.open do |_controller, terminal|
      $stdin.reopen(terminal)

      expect(Class.new(described_class).tty_state).to eq(Utils.popen_read("stty", "-g", in: :in).chomp)
    end
  end

  it "closes both pseudoterminal descriptors" do
    streams = T.let([], T::Array[IO])
    described_class.new.with_pty(passthrough_stdin: false) { |controller, worker| streams.push(controller, worker) }
    expect(streams.map(&:closed?)).to eq([true, true])
  end

  context "when running a sandbox command in a terminal" do
    sig { returns(NilClass) }
    subject(:run_in_terminal) do
      sandbox = described_class.new
      allow(sandbox).to receive_messages(sandbox_command: [], record_sandbox_log: nil)
      PTY.open do |_controller, terminal|
        $stdin.reopen(terminal)
        # IO#echo= also enables ECHONL, which GNU stty raw does not clear.
        Utils.safe_popen_read("stty", "echo", "-echonl", in: :in)
        allow(described_class).to receive(:tty_state).and_return(Utils.popen_read("stty", "-g", in: :in).chomp)
        echo_states << terminal.echo?
        allow(Utils).to receive(:safe_fork) do
          echo_states << terminal.echo?
          raise Interrupt
        end
        begin
          sandbox.run("true")
        ensure
          echo_states << terminal.echo?
        end
      end
      nil
    end

    sig { returns(T::Array[T::Boolean]) }
    let(:echo_states) { [] }

    it "disables terminal echo during passthrough and restores it after an interrupt", :aggregate_failures do
      expect { run_in_terminal }.to raise_error(Interrupt)
      expect(echo_states).to eq([true, false, true])
    end
  end
end
