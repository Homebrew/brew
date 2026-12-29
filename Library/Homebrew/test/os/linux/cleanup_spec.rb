# typed: strict
# frozen_string_literal: true

require "cleanup"

RSpec.describe Homebrew::Cleanup do
  sig { returns(Homebrew::Cleanup) }
  subject(:cleanup) { described_class.new }

  describe "#use_system_ruby?" do
    sig { returns(Pathname) }
    def path_ruby = HOMEBREW_PREFIX/"bin/ruby"

    sig { returns(Pathname) }
    def original_path_ruby = HOMEBREW_PREFIX/"sbin/ruby"

    # Whether the given Ruby passes Homebrew's version check script.
    sig { params(ruby: Pathname, new_enough: T::Boolean).void }
    def stub_version_check(ruby, new_enough)
      allow(SystemCommand).to receive(:quiet_system)
        .with(ruby, "--enable-frozen-string-literal", "--disable=gems,did_you_mean,rubyopt",
              HOMEBREW_LIBRARY_PATH/"utils/ruby_check_version_script.rb", RUBY_VERSION)
        .and_return(new_enough)
    end

    before do
      ENV.delete("HOMEBREW_FORCE_VENDOR_RUBY")
      [path_ruby, original_path_ruby].each do |ruby|
        ruby.dirname.mkpath
        ruby.write("#!/bin/sh\n")
        ruby.chmod 0755
      end
      ENV["PATH"] = path_ruby.dirname.to_s
      stub_const("ORIGINAL_PATHS", [original_path_ruby.dirname])
      allow(SystemCommand).to receive(:quiet_system).and_return(false)
    end

    it "is true when the Ruby on PATH is new enough for Homebrew" do
      stub_version_check(path_ruby, true)

      expect(cleanup.use_system_ruby?).to be(true)
    end

    it "is true when a Ruby on the PATH that Homebrew was started with is new enough" do
      stub_version_check(original_path_ruby, true)

      expect(cleanup.use_system_ruby?).to be(true)
    end

    it "is false when no Ruby is new enough for Homebrew" do
      expect(cleanup.use_system_ruby?).to be(false)
    end
  end
end
