# typed: strict
# frozen_string_literal: true

require "cleanup"

RSpec.describe Homebrew::Cleanup, :needs_macos do
  sig { returns(Homebrew::Cleanup) }
  subject(:cleanup) { described_class.new }

  describe "#use_system_ruby?" do
    sig { returns(Pathname) }
    let(:ruby) { HOMEBREW_PREFIX/"sbin/ruby" }

    before do
      ENV.delete("HOMEBREW_FORCE_VENDOR_RUBY")
      ENV["HOMEBREW_DEVELOPER"] = "1"
      ENV["HOMEBREW_USE_RUBY_FROM_PATH"] = "1"
      ruby.dirname.mkpath
      ruby.write("#!/bin/sh\n")
      ruby.chmod 0755
      stub_const("ORIGINAL_PATHS", [ruby.dirname])
    end

    it "is true for a developer whose Ruby from PATH is new enough for Homebrew" do
      allow(SystemCommand).to receive(:quiet_system)
        .with(ruby, "--enable-frozen-string-literal", "--disable=gems,did_you_mean,rubyopt",
              HOMEBREW_LIBRARY_PATH/"utils/ruby_check_version_script.rb", RUBY_VERSION)
        .and_return(true)

      expect(cleanup.use_system_ruby?).to be(true)
    end

    it "is false for a developer whose Ruby from PATH is too old for Homebrew" do
      allow(SystemCommand).to receive(:quiet_system).and_return(false)

      expect(cleanup.use_system_ruby?).to be(false)
    end

    it "is false when the vendored Ruby is forced" do
      ENV["HOMEBREW_FORCE_VENDOR_RUBY"] = "1"

      expect(cleanup.use_system_ruby?).to be(false)
    end

    it "is false without Ruby from PATH" do
      ENV.delete("HOMEBREW_USE_RUBY_FROM_PATH")

      expect(cleanup.use_system_ruby?).to be(false)
    end
  end
end
