# typed: strict
# frozen_string_literal: true

require "cask/artifact/abstract_uninstall"

RSpec.describe Cask::Artifact::AbstractUninstall, :needs_macos do
  describe "::parent_pid" do
    it "returns the parent of the current process" do
      expect(described_class.parent_pid(Process.pid)).to eq(Process.ppid)
    end
  end

  describe "::owner_uid" do
    it "returns the real user ID of the current process" do
      expect(described_class.owner_uid(Process.pid)).to eq(Process.uid)
    end
  end

  describe "::bundle_identifier_for_pid" do
    it "returns the bundle identifier of a running application" do
      application_pid = 123
      allow(MacOS::FFI::AppKit).to receive(:bundle_identifier_for_pid).with(application_pid)
                                                                      .and_return("com.example.app")

      expect(described_class.bundle_identifier_for_pid(application_pid)).to eq("com.example.app")
    end
  end
end
