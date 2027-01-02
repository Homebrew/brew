# typed: strict
# frozen_string_literal: true

require "utils/portable_ruby"

RSpec.describe Utils::PortableRuby do
  describe "::sync_bundler_version!" do
    sig { returns(Pathname) }
    let(:ruby_sh) { HOMEBREW_LIBRARY_PATH/"utils/ruby.sh" }

    before do
      stub_const("HOMEBREW_LIBRARY_PATH", mktmpdir)
      ruby_sh.dirname.mkpath
      ruby_sh.write <<~SH
        export HOMEBREW_REQUIRED_RUBY_VERSION="4.0"
        export HOMEBREW_BUNDLER_VERSION="4.0.1"
      SH
    end

    sig { params(bundler_version: String).void }
    def vendor_bundler(bundler_version)
      gems = HOMEBREW_LIBRARY_PATH/"vendor/portable-ruby/4.0.2_1/lib/ruby/gems/4.0.0/gems"
      (gems/"bundler-#{bundler_version}").mkpath
    end

    it "writes the vendored bundler's version to `utils/ruby.sh` and returns it", :aggregate_failures do
      vendor_bundler("4.0.20")

      expect(described_class.sync_bundler_version!("4.0.2_1")).to eq("4.0.20")
      expect(ruby_sh.read).to eq <<~SH
        export HOMEBREW_REQUIRED_RUBY_VERSION="4.0"
        export HOMEBREW_BUNDLER_VERSION="4.0.20"
      SH
    end

    it "does not rewrite `utils/ruby.sh` when it already has the vendored bundler's version" do
      vendor_bundler("4.0.1")

      expect { described_class.sync_bundler_version!("4.0.2_1") }.not_to(change { ruby_sh.stat.ino })
    end

    it "fails when the portable-ruby has no vendored bundler" do
      expect { described_class.sync_bundler_version!("4.0.2_1") }
        .to raise_error(SystemExit)
        .and output(/Cannot find vendored bundler for portable-ruby 4\.0\.2_1\./).to_stderr
    end
  end
end
