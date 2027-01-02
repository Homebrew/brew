# typed: strict
# frozen_string_literal: true

require "install"

RSpec.describe Homebrew::Install, :needs_macos do
  describe "::check_prefix" do
    it "refuses to install under Rosetta 2 in the ARM default prefix" do
      stub_const("HOMEBREW_MACOS_ARM_DEFAULT_PREFIX", "/opt/homebrew")
      stub_const("HOMEBREW_PREFIX", Pathname("/opt/homebrew"))
      allow(Hardware::CPU).to receive_messages(intel?: true, in_rosetta2?: true)

      expect { described_class.check_prefix }
        .to raise_error(SystemExit)
        .and output(/Cannot install under Rosetta 2 in ARM default prefix/).to_stderr
    end

    it "refuses to install on Intel in the ARM default prefix" do
      stub_const("HOMEBREW_MACOS_ARM_DEFAULT_PREFIX", "/opt/homebrew")
      stub_const("HOMEBREW_PREFIX", Pathname("/opt/homebrew"))
      allow(Hardware::CPU).to receive_messages(intel?: true, in_rosetta2?: false)

      expect { described_class.check_prefix }
        .to raise_error(SystemExit)
        .and output(/Cannot install on Intel processor in ARM default prefix/).to_stderr
    end

    it "refuses to install on ARM in the Intel default prefix" do
      stub_const("HOMEBREW_PREFIX", Pathname(HOMEBREW_DEFAULT_PREFIX))
      allow(Hardware::CPU).to receive_messages(intel?: false, in_rosetta2?: false, arm?: true)

      expect { described_class.check_prefix }
        .to raise_error(SystemExit)
        .and output(/Cannot install in Homebrew on ARM processor in Intel default prefix/).to_stderr
    end
  end
end
