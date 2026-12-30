# typed: strict
# frozen_string_literal: true

require "sandbox"

RSpec.describe Sandbox do
  describe "::executable_name" do
    it "is not implemented by the shared sandbox" do
      expect { described_class.executable_name }
        .to raise_error(NotImplementedError, "Sandbox is not implemented for this OS.")
    end
  end

  describe "::executable" do
    it "skips search paths that cannot be expanded" do
      directory = mktmpdir
      FileUtils.touch directory/"sandbox-tool"
      FileUtils.chmod "+x", directory/"sandbox-tool"
      allow(described_class).to receive(:executable_name).and_return("sandbox-tool")
      stub_const("ORIGINAL_PATHS", [])
      ENV["PATH"] = "~homebrew-missing-user/bin:#{directory}"

      expect(described_class.executable).to eq directory/"sandbox-tool"
    end
  end
end
