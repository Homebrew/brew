# typed: strict
# frozen_string_literal: true

require "readall"

RSpec.describe Readall, :needs_macos do
  sig { returns(Tap) }
  let(:tap) { Tap.fetch("homebrew", "foo") }

  sig { params(stanzas: String).returns(Pathname) }
  def write_cask(stanzas = "")
    tap.cask_dir.mkpath
    cask_file = tap.cask_dir/"readall-test.rb"
    cask_file.write <<~RUBY
      cask "readall-test" do
        version "1.0"
        #{stanzas}
        name "Readall Test"
        homepage "https://brew.sh/"
      end
    RUBY
    cask_file
  end

  describe "::valid_casks?" do
    before { allow(MacOS).to receive(:version).and_return(MacOSVersion.new("14")) }

    it "rejects a cask without a URL for the current macOS version", :aggregate_failures do
      cask_file = write_cask("depends_on macos: :sonoma")

      expect { expect(described_class.valid_casks?(tap, files: [cask_file])).to be(false) }
        .to output(/Invalid cask \(macOS 14 on \w+\): #{Regexp.escape(cask_file.to_s)}\nMissing URL/).to_stderr
    end

    it "accepts a cask without a URL that does not support the current macOS version" do
      cask_file = write_cask("depends_on macos: :sequoia")

      expect(described_class.valid_casks?(tap, files: [cask_file])).to be(true)
    end

    it "rejects a cask without a URL for the given macOS version" do
      cask_file = write_cask("depends_on macos: :sequoia")

      expect { described_class.valid_casks?(tap, os_name: :sequoia, files: [cask_file]) }
        .to output(/Invalid cask \(macOS 15 on \w+\)/).to_stderr
    end

    it "re-raises an interrupt" do
      cask_file = write_cask
      allow(Cask::CaskLoader).to receive(:from_tap_path).and_raise(Interrupt)

      expect { described_class.valid_casks?(tap, files: [cask_file]) }.to raise_error(Interrupt)
    end
  end
end
