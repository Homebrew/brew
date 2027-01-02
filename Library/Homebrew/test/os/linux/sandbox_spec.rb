# typed: strict
# frozen_string_literal: true

require "sandbox"

RSpec.describe Sandbox do
  before { described_class.reset_state! }
  after { described_class.reset_state! }

  describe "::reset_state!" do
    it "forgets the cached Landlock state" do
      allow(Homebrew::EnvConfig).to receive(:sandbox_linux?).and_return(false, true)
      allow(Sandbox::Landlock).to receive(:landlock_create_ruleset).with(nil, 0, 1).and_return(6)

      expect { described_class.reset_state! }
        .to change(described_class, :state).from(:config_disabled).to(:available)
    end
  end

  describe "::terminal_ioctl_request" do
    it "is the request that gives a process a controlling terminal on Linux" do
      tiocsctty = 0x540E

      expect(described_class.terminal_ioctl_request).to eq(tiocsctty)
    end
  end

  describe "::full_write_isolation?" do
    it "is false, as Landlock cannot restrict changing the permissions of a file" do
      expect(described_class.full_write_isolation?).to be(false)
    end
  end

  describe "#capture" do
    it "runs the command that Landlock prepared" do
      landlock = instance_double(Sandbox::Landlock, command: ["/bin/echo", "prepared"], apply!: nil, cleanup: nil)
      allow(Sandbox::Landlock).to receive(:new).and_return(landlock)

      expect(described_class.new.capture("/bin/echo", args: ["original"]).stdout).to eq("prepared\n")
    end
  end

  describe "#apply!" do
    it "restricts the current process with the profile's Landlock rules" do
      sandbox = described_class.new
      # The real backend would restrict the test process itself.
      landlock = instance_double(Sandbox::Landlock)
      allow(Sandbox::Landlock).to receive(:new).with(sandbox.profile).and_return(landlock)
      expect(landlock).to receive(:apply!)

      sandbox.apply!
    end
  end
end
