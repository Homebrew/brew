# typed: strict
# frozen_string_literal: true

require "cmd/rbenv-sync"
require "cmd/shared_examples/args_parse"

RSpec.describe Homebrew::Cmd::RbenvSync do
  it_behaves_like "parseable arguments"
  it_behaves_like "a documented command", "rbenv-sync"

  describe "#run" do
    sig { returns(Pathname) }
    let(:rbenv_root) { mktmpdir }

    sig { returns(Pathname) }
    def rbenv_versions = rbenv_root/"versions"

    sig { params(version: String).returns(Pathname) }
    def ruby_keg(version)
      keg = HOMEBREW_CELLAR/"ruby@3.2"/version
      keg.mkpath
      keg
    end

    sig { returns(T::Hash[String, Pathname]) }
    def synced_versions
      described_class.new([]).run
      rbenv_versions.children.select(&:symlink?).to_h { |link| [link.basename.to_s, link.readlink] }
    end

    before { ENV["HOMEBREW_RBENV_ROOT"] = rbenv_root.to_s }

    it "links every patch version up to the installed one to its keg" do
      keg = ruby_keg("3.2.2")

      expect(synced_versions).to eq({ "3.2.0" => keg, "3.2.1" => keg, "3.2.2" => keg })
    end

    it "only links the installed patch version when syncing strictly" do
      ENV["HOMEBREW_ENV_SYNC_STRICT"] = "1"
      keg = ruby_keg("3.2.2")

      expect(synced_versions).to eq({ "3.2.2" => keg })
    end

    it "links to ~/.rbenv by default" do
      ENV.delete("HOMEBREW_RBENV_ROOT")
      allow(Dir).to receive(:home).and_return(rbenv_root.to_s)
      keg = ruby_keg("3.2.0")
      described_class.new([]).run

      expect((rbenv_root/".rbenv/versions/3.2.0").readlink).to eq(keg)
    end

    it "keeps existing user installations" do
      (rbenv_versions/"3.2.0").mkpath
      keg = ruby_keg("3.2.1")

      expect(synced_versions).to eq({ "3.2.1" => keg })
    end

    it "removes links to versions that are no longer installed" do
      rbenv_versions.mkpath
      FileUtils.ln_s HOMEBREW_CELLAR/"ruby@3.1/3.1.0", rbenv_versions/"3.1.0"
      keg = ruby_keg("3.2.0")

      expect(synced_versions).to eq({ "3.2.0" => keg })
    end

    it "removes its lock once it has finished" do
      described_class.new([]).run

      expect(rbenv_root.children).to eq([rbenv_versions])
    end

    it "does nothing while another sync is running" do
      FileUtils.touch rbenv_root/".rbenv_sync_running"
      ruby_keg("3.2.0")
      described_class.new([]).run

      expect(rbenv_versions).not_to exist
    end
  end
end
