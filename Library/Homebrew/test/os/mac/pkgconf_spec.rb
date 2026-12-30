# typed: strict
# frozen_string_literal: true

require "extend/os/mac/pkgconf"

RSpec.describe Homebrew::Pkgconf do
  describe "::macos_sdk_mismatch" do
    it "is nil when the macOS version that pkgconf was built on cannot be parsed" do
      pkgconf = instance_double(Formula, any_version_installed?: true)
      allow(OS::Mac).to receive(:version).and_return(MacOSVersion.new(HOMEBREW_MACOS_NEWEST_SUPPORTED))
      allow(Formula).to receive(:[]).with("pkgconf").and_return(pkgconf)
      allow(Tab).to receive(:for_formula).with(pkgconf)
                                         .and_return(instance_double(Tab, built_on: { "os_version" => "macOS \0" }))

      expect(described_class.macos_sdk_mismatch).to be_nil
    end
  end
end
