# typed: true
# frozen_string_literal: true

require "extend/ENV"

RSpec.describe SharedEnvExtension do
  subject(:env) { {}.extend(described_class) }

  describe "#effective_arch" do
    it "is the requested architecture when building a bottle for one" do
      env.setup_build_environment(build_bottle: true, bottle_arch: "core2")

      expect(env.effective_arch).to eq(:core2)
    end

    it "is the oldest supported CPU when building a bottle for no particular architecture" do
      allow(Hardware).to receive(:oldest_cpu).and_return(:nehalem)
      env.setup_build_environment(build_bottle: true)

      expect(env.effective_arch).to eq(:nehalem)
    end

    it "is the native architecture of an Intel or ARM processor when not building a bottle" do
      allow(Hardware::CPU).to receive_messages(intel?: false, arm?: true)

      expect(env.effective_arch).to eq(:native)
    end

    it "is unknown for other processors" do
      allow(Hardware::CPU).to receive_messages(intel?: false, arm?: false)

      expect(env.effective_arch).to eq(:dunno)
    end
  end
end
