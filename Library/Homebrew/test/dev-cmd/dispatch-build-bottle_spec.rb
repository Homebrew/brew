# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/dispatch-build-bottle"

RSpec.describe Homebrew::DevCmd::DispatchBuildBottle do
  it_behaves_like "parseable arguments"

  describe "#run" do
    before { stub_formula_loader(formula("testball", url: "https://brew.sh/testball-1.0.tar.gz")) }

    it "dispatches the default workflow for macOS runners given as bottle tags or runner names",
       :aggregate_failures do
      expect(GitHub).to receive(:workflow_dispatch_event).with(
        "Homebrew", "homebrew-core", "dispatch-build-bottle.yml", "main",
        runner: "11-arm64,12,13-arm64,14,15", formula: "testball", upload: false
      )

      expect { described_class.new(["--macos=arm64_big_sur,monterey,13-arm64,14-x86_64,15", "testball"]).run }
        .to output(%r{Dispatching homebrew/core bottling request of formula "testball" for 11-arm64, 12, 13-arm64})
        .to_stdout
    end

    it "passes the optional inputs and Linux runners to the requested workflow of the requested tap",
       :aggregate_failures do
      expect(GitHub).to receive(:workflow_dispatch_event).with(
        "someuser", "homebrew-sometap", "custom.yml", "main",
        runner: "ubuntu-latest,#{OS::LINUX_CI_ARM_RUNNER}", formula: "testball", timeout: "90", issue: "123",
        upload: true
      )

      expect do
        described_class.new(
          ["--tap=someuser/sometap", "--workflow=custom.yml", "--timeout=90", "--issue=123", "--upload", "--linux",
           "--linux-arm64", "testball"],
        ).run
      end.to output(%r{Dispatching someuser/sometap bottling request}).to_stdout
    end

    it "dispatches to the self-hosted Linux runner", :aggregate_failures do
      expect(GitHub).to receive(:workflow_dispatch_event).with(
        "Homebrew", "homebrew-core", "dispatch-build-bottle.yml", "main",
        runner: "linux-self-hosted-1", formula: "testball", upload: false
      )

      expect { described_class.new(["--linux-self-hosted", "testball"]).run }
        .to output(/for linux-self-hosted-1/).to_stdout
    end

    it "requires a runner option" do
      expect { described_class.new(["testball"]).run }
        .to raise_error(UsageError, /Must specify `--macos`, `--linux`, `--linux-arm64`, or `--linux-self-hosted`/)
    end
  end
end
