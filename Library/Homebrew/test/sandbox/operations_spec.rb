# typed: strict
# frozen_string_literal: true

require "sandbox"

RSpec.describe Sandbox do
  describe "::with_preserved_brew_file" do
    sig { returns(Pathname) }
    let(:brew_file) { mktmpdir/"bin/brew" }

    before do
      stub_const("HOMEBREW_PREFIX", brew_file.dirname.parent)
      allow(described_class).to receive(:full_write_isolation?).and_return(false)
      brew_file.dirname.mkpath
      brew_file.write "#!/bin/sh\n"
      brew_file.chmod 0755
    end

    it "restores a regular `bin/brew` that a sandboxed process replaced", :aggregate_failures do
      described_class.with_preserved_brew_file do
        brew_file.write "malicious\n"
        brew_file.chmod 0777
      end

      expect(brew_file.read).to eq "#!/bin/sh\n"
      expect(brew_file.stat.mode & 07777).to eq 0755
    end

    it "restores the mode of `bin/brew` when only that changed" do
      described_class.with_preserved_brew_file { brew_file.chmod 0700 }

      expect(brew_file.stat.mode & 07777).to eq 0755
    end
  end
end
