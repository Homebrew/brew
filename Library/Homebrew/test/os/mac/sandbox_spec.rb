# typed: strict
# frozen_string_literal: true

require "sandbox"

RSpec.describe Sandbox do
  describe "::state" do
    test_each_hash({ true => :available, false => :unavailable }) do |available, state|
      it "is :#{state} when available is #{available}" do
        allow(described_class).to receive(:available?).and_return(available)

        expect(described_class.state).to eq(state)
      end
    end
  end

  describe "::nested_sandbox?" do
    it "asks macOS whether this process is in a sandbox" do
      address = 1
      allow(Fiddle).to receive(:dlopen).with(nil).and_return({ "sandbox_check" => address })
      allow(Fiddle::Function).to receive(:new).with(address, any_args)
                                              .and_return(instance_double(Fiddle::Function, call: 1))

      expect(described_class.nested_sandbox?).to be(true)
    end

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
