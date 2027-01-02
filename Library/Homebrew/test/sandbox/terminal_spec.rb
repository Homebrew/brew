# typed: strict
# frozen_string_literal: true

require "sandbox"

RSpec.describe Sandbox do
  describe "::terminal_ioctl_request", :needs_generic_os do
    it "is not implemented on a generic OS" do
      expect { described_class.terminal_ioctl_request }
        .to raise_error(NotImplementedError, "Sandbox is not implemented for this OS.")
    end
  end

  describe "#with_pty" do
    it "gives the pseudoterminal the size of the parent terminal" do
      allow($stdout).to receive_messages(tty?: true, winsize: [12, 34])
      size = T.let(nil, T.nilable(String))

      described_class.new.with_pty(passthrough_stdin: false) do |_controller, worker|
        size = IO.popen(["stty", "size"], in: worker, &:read)
      end

      expect(size).to eq "12 34\n"
    end
  end
end
