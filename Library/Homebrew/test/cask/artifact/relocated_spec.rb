# typed: true
# frozen_string_literal: true

require "cask/artifact/relocated"

RSpec.describe Cask::Artifact::Relocated, :cask do
  let(:cask) do
    Cask::Cask.new("test-cask") do
      url "file://#{TEST_FIXTURE_DIR}/cask/caffeine.zip"
      homepage "https://brew.sh/"
      version "1.0"
      sha256 "67cdb8a02803ef37fdbf7e0be205863172e41a561ca446cd84f0d7ab35a99d94"
    end
  end

  let(:command) { NeverSudoSystemCommand }
  let(:artifact) { described_class.new(cask, "test_file.txt") }

  describe "#altname_metadata_supported?" do
    it "supports alternate name metadata only on macOS" do
      expect(artifact.altname_metadata_supported?).to eq(OS.mac?)
    end
  end

  describe "#to_a" do
    it "returns the source and any target that was given", :aggregate_failures do
      expect(artifact.to_a).to eq(["test_file.txt"])
      expect(described_class.new(cask, "test_file.txt", target: "renamed.txt").to_a)
        .to eq(["test_file.txt", { target: "renamed.txt" }])
    end
  end

  describe "#add_altname_metadata" do
    let(:file) { Pathname("/tmp/test_file.txt") }
    let(:altname) { Pathname("alternate_name.txt") }

    before do
      allow(file).to receive_messages(basename: Pathname("test_file.txt"), writable?: true, realpath: file)
    end

    context "when alternate name metadata is unsupported" do
      before do
        allow(artifact).to receive(:altname_metadata_supported?).and_return(false)
      end

      it "is a no-op and does not call xattr commands" do
        expect(command).not_to receive(:run)

        artifact.add_altname_metadata(file, altname, command: command)
      end
    end

    context "when alternate name metadata is supported" do
      before do
        allow(artifact).to receive(:altname_metadata_supported?).and_return(true)
        allow(command).to receive(:run).and_return(instance_double(SystemCommand::Result, stdout: ""))
        allow(command).to receive(:run!)
      end

      it "calls xattr commands to set metadata", :aggregate_failures do
        expect(command).to receive(:run).with("/usr/bin/xattr",
                                              args:         ["-p", "com.apple.metadata:kMDItemAlternateNames", file],
                                              print_stderr: false)
        expect(command).to receive(:run!).twice

        artifact.add_altname_metadata(file, altname, command: command)
      end
    end
  end
end
