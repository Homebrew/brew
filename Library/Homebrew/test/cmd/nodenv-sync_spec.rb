# typed: strict
# frozen_string_literal: true

require "cmd/nodenv-sync"
require "cmd/shared_examples/args_parse"

RSpec.describe Homebrew::Cmd::NodenvSync do
  it_behaves_like "parseable arguments"
  it_behaves_like "a documented command", "nodenv-sync"

  describe "#run" do
    sig { returns(Pathname) }
    let(:nodenv_root) { mktmpdir }

    sig { returns(Pathname) }
    def nodenv_versions = nodenv_root/"versions"

    sig { params(version: String).returns(Pathname) }
    def node_keg(version)
      keg = HOMEBREW_CELLAR/"node@19"/version
      keg.mkpath
      keg
    end

    sig { returns(T::Hash[String, Pathname]) }
    def synced_versions
      described_class.new([]).run
      nodenv_versions.children.select(&:symlink?).to_h { |link| [link.basename.to_s, link.readlink] }
    end

    before { ENV["HOMEBREW_NODENV_ROOT"] = nodenv_root.to_s }

    it "links every minor and patch version up to the installed one to its keg" do
      keg = node_keg("19.1.1")

      expect(synced_versions).to eq({ "19.0.0" => keg, "19.0.1" => keg, "19.1.0" => keg, "19.1.1" => keg })
    end

    it "only links the installed version when syncing strictly" do
      ENV["HOMEBREW_ENV_SYNC_STRICT"] = "1"
      keg = node_keg("19.1.1")

      expect(synced_versions).to eq({ "19.1.1" => keg })
    end

    it "links to ~/.nodenv by default" do
      ENV.delete("HOMEBREW_NODENV_ROOT")
      allow(Dir).to receive(:home).and_return(nodenv_root.to_s)
      keg = node_keg("19.0.0")
      described_class.new([]).run

      expect((nodenv_root/".nodenv/versions/19.0.0").readlink).to eq(keg)
    end

    it "keeps existing user installations" do
      (nodenv_versions/"19.0.0").mkpath
      keg = node_keg("19.0.1")

      expect(synced_versions).to eq({ "19.0.1" => keg })
    end

    it "removes links to versions that are no longer installed" do
      nodenv_versions.mkpath
      FileUtils.ln_s HOMEBREW_CELLAR/"node@18/18.0.0", nodenv_versions/"18.0.0"
      keg = node_keg("19.0.0")

      expect(synced_versions).to eq({ "19.0.0" => keg })
    end

    it "removes its lock once it has finished" do
      described_class.new([]).run

      expect(nodenv_root.children).to eq([nodenv_versions])
    end

    it "does nothing while another sync is running" do
      FileUtils.touch nodenv_root/".nodenv_sync_running"
      node_keg("19.0.0")
      described_class.new([]).run

      expect(nodenv_versions).not_to exist
    end
  end
end
