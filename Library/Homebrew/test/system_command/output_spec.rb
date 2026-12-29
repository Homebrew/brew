# typed: strict
# frozen_string_literal: true

require "system_command"

RSpec.describe SystemCommand do
  context "when interrupted before the command has its own process group" do
    before do
      allow(Utils::Timer).to receive(:remaining).and_raise(Interrupt)
      allow(Process).to receive(:kill).and_call_original
      allow(Process).to receive(:kill).with("INT", satisfy(&:negative?)).and_raise(Errno::ESRCH)
    end

    it "interrupts the command's own process instead", :aggregate_failures do
      expect(Process).to receive(:kill).with("INT", satisfy(&:positive?)).and_call_original

      expect { described_class.run("sleep", args: ["5"]) }.to raise_error(Interrupt)
    end
  end
end
