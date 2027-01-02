# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "cmd/unpin"

RSpec.describe Homebrew::Cmd::Unpin do
  it_behaves_like "parseable arguments"

  it "unpins Formula and Cask versions", :aggregate_failures, :cask, :integration_test do
    setup_test_formula "testball", tab_attributes: { installed_on_request: true }
    Formula["testball"].pin
    cask = Cask::CaskLoader.load("local-caffeine")
    InstallHelper.stub_cask_installation(cask)
    cask.pin

    expect { brew "unpin", "testball", "local-caffeine" }
      .to not_to_output.to_stderr
      .and be_a_success

    expect(Formula["testball"]).not_to be_pinned
    expect(cask).not_to be_pinned
  end

  it "removes a dangling Cask pin", :aggregate_failures, :cask do
    cask = Cask::CaskLoader.load("local-caffeine")
    InstallHelper.stub_cask_installation(cask)
    cask.pin
    FileUtils.rm_r(cask.caskroom_path/"1.2.3")

    expect(cask).not_to be_pinned
    expect(cask.pin_path).to be_a_symlink

    expect { described_class.new(["--cask", "local-caffeine"]).run }
      .to not_to_output.to_stderr

    expect(cask.pin_path).not_to be_a_symlink
  end

  it "reports formulae that are not installed or not pinned" do
    cmd = described_class.new(["missing", "unpinned"])
    formulae = cmd.args.named.map { |name| formula(name, url: "https://brew.sh/#{name}-1.0") }
    (HOMEBREW_CELLAR/"unpinned/1.0").mkpath
    allow(cmd.args.named).to receive(:to_resolved_formulae_to_casks).and_return([formulae, []])

    expect { cmd.run }.to output("Error: missing not installed\nWarning: unpinned not pinned\n").to_stderr
  end

  it "reports casks that are not installed or not pinned", :cask do
    cmd = described_class.new(["--cask", "local-transmission", "local-caffeine"])
    casks = cmd.args.named.map { |token| Cask::CaskLoader.load(token) }
    InstallHelper.stub_cask_installation(casks.fetch(1))
    allow(cmd.args.named).to receive(:to_resolved_formulae_to_casks).and_return([[], casks])

    expect { cmd.run }
      .to output("Error: local-transmission not installed\nWarning: local-caffeine not pinned\n").to_stderr
  end
end
