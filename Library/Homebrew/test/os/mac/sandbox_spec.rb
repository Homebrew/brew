# typed: strict
# frozen_string_literal: true

require "sandbox"

RSpec.describe Sandbox do
  describe "::nested_sandbox?" do
    it "is false when the sandbox check cannot be loaded" do
      allow(Fiddle).to receive(:dlopen).and_raise(Fiddle::DLError)

      expect(described_class.nested_sandbox?).to be(false)
    end
  end

  describe "::terminal_ioctl_request" do
    it "is the request that makes a terminal the controlling terminal" do
      tiocsctty = 0x20007461

      expect(described_class.terminal_ioctl_request).to eq(tiocsctty)
    end
  end
end
