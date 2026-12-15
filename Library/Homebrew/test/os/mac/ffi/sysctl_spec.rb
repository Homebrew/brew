# typed: strict
# frozen_string_literal: true

require "os/mac/ffi/sysctl"

RSpec.describe OS::Mac::FFI::Sysctl, :needs_macos do
  describe ".integer" do
    it "returns the same value as `sysctl -n`" do
      sysctl_output = Utils.popen_read("/usr/sbin/sysctl", "-n", "hw.cputype")
      expect(described_class.integer("hw.cputype")).to eq sysctl_output.to_i
    end

    it "returns 0 for an unknown key" do
      expect(described_class.integer("homebrew.nonexistent")).to eq 0
    end
  end
end
