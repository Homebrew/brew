# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "cmd/unpin"

RSpec.describe Homebrew::Cmd::Unpin do
  sig { returns(Cask::Cask) }
  let(:cask) { Cask::CaskLoader.load("local-caffeine") }

  it_behaves_like "parseable arguments"

  context "with pinned formula and cask versions" do
    before do
      setup_test_formula "testball", tab_attributes: { installed_on_request: true }
      Formula["testball"].pin
      InstallHelper.stub_cask_installation(cask)
      cask.pin
    end

    it "unpins both versions", :aggregate_failures, :cask, :integration_test do
      expect { brew "unpin", "testball", "local-caffeine" }.to not_to_output.to_stderr.and be_a_success

      expect(Formula["testball"]).not_to be_pinned
      expect(cask).not_to be_pinned
    end
  end

  context "with a dangling cask pin" do
    before do
      InstallHelper.stub_cask_installation(cask)
      cask.pin
      FileUtils.rm_r(cask.caskroom_path/"1.2.3")
    end

    it "removes the pin", :aggregate_failures, :cask do
      expect(cask).not_to be_pinned
      expect(cask.pin_path).to be_a_symlink

      expect { described_class.new(["--cask", "local-caffeine"]).run }.to not_to_output.to_stderr

      expect(cask.pin_path).not_to be_a_symlink
    end
  end
end
