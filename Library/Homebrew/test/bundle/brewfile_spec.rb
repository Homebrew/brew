# typed: true
# frozen_string_literal: true

require "bundle"
require "bundle/brewfile"

RSpec.describe Homebrew::Bundle::Brewfile do
  it "identifies the missing Brewfile" do
    file = (mktmpdir/"Alternate").to_s
    expect { described_class.read(file:) }.to raise_error(RuntimeError, "No Brewfile found at #{file}")
  end

  describe ".path" do
    before do
      ENV.delete("HOMEBREW_BUNDLE_FILE")
      ENV.delete("HOMEBREW_BUNDLE_FILE_GLOBAL")
    end

    test_each([nil, "", "/path/to/Brewfile"]) do |bundle_file|
      context "when HOMEBREW_BUNDLE_FILE is #{bundle_file.inspect}" do
        before { ENV["HOMEBREW_BUNDLE_FILE"] = bundle_file }

        it "expands a relative file" do
          expect(described_class.path(file: "path/to/Brewfile")).to eq(Pathname.pwd/"path/to/Brewfile")
        end

        it "uses an absolute file" do
          expect(described_class.path(file: "/tmp/random_file")).to eq(Pathname.new("/tmp/random_file"))
        end

        it "reads - from stdin" do
          expect(described_class.path(file: "-")).to eq(Pathname.new("/dev/stdin"))
        end

        it "writes - to stdout" do
          expect(described_class.path(file: "-", dash_writes_to_stdout: true)).to eq(Pathname.new("/dev/stdout"))
        end
      end
    end

    context "with a global Brewfile" do
      let(:home) { mktmpdir }
      let(:config_home) { home/".homebrew" }

      before do
        ENV["HOME"] = home.to_s
        ENV["HOMEBREW_USER_CONFIG_HOME"] = config_home.to_s
      end

      test_each([nil, ""]) do |bundle_file|
        it "uses ~/.Brewfile when HOMEBREW_BUNDLE_FILE is #{bundle_file.inspect}" do
          ENV["HOMEBREW_BUNDLE_FILE"] = bundle_file

          expect(described_class.path(global: true)).to eq(home/".Brewfile")
        end
      end

      it "uses HOMEBREW_BUNDLE_FILE_GLOBAL when set" do
        ENV["HOMEBREW_BUNDLE_FILE_GLOBAL"] = "/path/to/Brewfile"

        expect(described_class.path(global: true)).to eq(Pathname.new("/path/to/Brewfile"))
      end

      it "rejects HOMEBREW_BUNDLE_FILE" do
        ENV["HOMEBREW_BUNDLE_FILE"] = "/path/to/Brewfile"

        expect { described_class.path(global: true) }.to raise_error(RuntimeError)
      end

      it "prefers an existing config Brewfile to ~/.Brewfile" do
        config_home.mkpath
        (config_home/"Brewfile").write("")
        (home/".Brewfile").write("")

        expect(described_class.path(global: true)).to eq(config_home/"Brewfile")
      end

      it "uses an existing config directory when neither file exists" do
        config_home.mkpath

        expect(described_class.path(global: true)).to eq(config_home/"Brewfile")
      end

      it "uses an existing ~/.Brewfile when the config directory is empty" do
        config_home.mkpath
        (home/".Brewfile").write("")

        expect(described_class.path(global: true)).to eq(home/".Brewfile")
      end
    end

    it "uses HOMEBREW_BUNDLE_FILE when no file is specified" do
      ENV["HOMEBREW_BUNDLE_FILE"] = "/path/to/Brewfile"

      expect(described_class.path).to eq(Pathname.new("/path/to/Brewfile"))
    end

    test_each([nil, ""]) do |bundle_file|
      it "defaults to the local Brewfile when HOMEBREW_BUNDLE_FILE is #{bundle_file.inspect}" do
        ENV["HOMEBREW_BUNDLE_FILE"] = bundle_file

        expect(described_class.path).to eq(Pathname.pwd/"Brewfile")
      end
    end
  end
end
