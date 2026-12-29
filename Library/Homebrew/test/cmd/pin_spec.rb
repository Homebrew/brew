# typed: strict
# frozen_string_literal: true

require "cmd/pin"
require "cmd/shared_examples/args_parse"

RSpec.describe Homebrew::Cmd::Pin do
  it_behaves_like "parseable arguments"

  it "pins Formula and Cask versions", :aggregate_failures, :cask, :integration_test do
    setup_test_formula "testball", tab_attributes: { installed_on_request: true }
    cask = Cask::CaskLoader.load("local-caffeine")
    InstallHelper.stub_cask_installation(cask)

    expect { brew "pin", "testball", "local-caffeine" }
      .to not_to_output.to_stderr
      .and be_a_success

    expect(Formula["testball"]).to be_pinned
    expect(cask).to be_pinned
    expect(cask.pinned_version).to eq("1.2.3")
    cask.unpin
  end

  it "warns when pinning a Cask with auto_updates true", :cask do
    cask = Cask::CaskLoader.load("auto-updates")
    InstallHelper.stub_cask_installation(cask)

    expect { described_class.new(["--cask", "auto-updates"]).run }
      .to output(/auto-updates has `auto_updates true`.*outside Homebrew/).to_stderr

    cask.unpin
  end

  context "with a Formula whose commands are shadowed by a linked sibling Formula" do
    sig { returns(Homebrew::Cmd::Pin) }
    let(:cmd) { described_class.new(["testball@1"]) }

    before do
      package = formula("testball@1", url: "testball-1.0")
      caveats = instance_double(Caveats, pinned_sibling_text: "testball@1 is pinned, but testball (2.0) is linked.\n")
      allow(package).to receive_messages(pinnable?: true, pin: nil)
      allow(Caveats).to receive(:new).with(package).and_return(caveats)
      allow(cmd.args.named).to receive(:to_resolved_formulae_to_casks).and_return([[package], []])
    end

    it "prints the pinned sibling warning" do
      expect { cmd.run }.to output("Warning: testball@1 is pinned, but testball (2.0) is linked.\n").to_stderr
    end
  end

  it "warns when a Formula is already pinned" do
    package = instance_double(Formula, pinned?: true, full_name: "testball")
    cmd = described_class.new(["testball"])
    allow(cmd.args.named).to receive(:to_resolved_formulae_to_casks).and_return([[package], []])

    expect { cmd.run }.to output("Warning: testball already pinned\n").to_stderr
  end

  it "fails with an uninstalled Formula", :aggregate_failures do
    package = instance_double(Formula, pinned?: false, pinnable?: false, full_name: "testball")
    cmd = described_class.new(["testball"])
    allow(cmd.args.named).to receive(:to_resolved_formulae_to_casks).and_return([[package], []])

    expect { cmd.run }.to output(/testball not installed/).to_stderr
    expect(Homebrew).to have_failed
  end
end
