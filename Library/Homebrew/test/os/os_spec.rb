# typed: strict
# frozen_string_literal: true

RSpec.describe OS do
  describe "::kernel_version" do
    it "is not NULL" do
      expect(described_class.kernel_version).not_to be_null
    end
  end

  test_each_hash("linux" => [true, false], "macos" => [false, true], "generic_os" => [false, false]) do |os, expected|
    it "is the operating system that `brew tests` simulates (#{os})" do
      ENV.delete("HOMEBREW_TEST_GENERIC_OS")
      ENV["HOMEBREW_TEST_SIMULATED_OS"] = os

      expect([described_class.linux?, described_class.mac?]).to eq(expected)
    end
  end

  describe "::kernel_name" do
    it "returns Linux on Linux", :needs_linux do
      expect(described_class.kernel_name).to eq "Linux"
    end

    it "returns Darwin on macOS", :needs_mac_tools, :needs_macos do
      expect(described_class.kernel_name).to eq "Darwin"
    end
  end
end
