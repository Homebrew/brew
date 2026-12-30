# typed: strict
# frozen_string_literal: true

require "os/mac/ffi/app_kit"

RSpec.describe MacOS::FFI::AppKit, :needs_macos do
  describe ".bundle_identifier_for_pid" do
    it "returns the bundle identifier of a running application" do
      finder_pid = Utils.popen_read("/usr/bin/pgrep", "-x", "Finder").strip.to_i
      skip "Finder is not running." if finder_pid.zero?

      expect(described_class.bundle_identifier_for_pid(finder_pid)).to eq "com.apple.finder"
    end

    it "returns the bundle identifier as a string" do
      identifier = Fiddle::Pointer["com.example.app"]
      allow(MacOS::FFI::ObjectiveC).to receive(:message_send).and_return(identifier)

      expect(described_class.bundle_identifier_for_pid(Process.pid)).to eq("com.example.app")
    end

    it "returns nil for a process that is not an application" do
      expect(described_class.bundle_identifier_for_pid(Process.pid)).to be_nil
    end

    it "returns nil for an application without a bundle identifier" do
      application = Fiddle::Pointer.new(1)
      allow(MacOS::FFI::ObjectiveC).to receive(:message_send).and_return(application)
      allow(MacOS::FFI::ObjectiveC).to receive(:message_send)
        .with(application, "bundleIdentifier", [], Fiddle::TYPE_VOIDP)
        .and_return(Fiddle::Pointer.new(0))

      expect(described_class.bundle_identifier_for_pid(Process.pid)).to be_nil
    end

    it "returns nil for a process that does not exist" do
      expect(described_class.bundle_identifier_for_pid(-1)).to be_nil
    end
  end
end
