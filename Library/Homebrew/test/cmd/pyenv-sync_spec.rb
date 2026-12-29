# typed: strict
# frozen_string_literal: true

require "cmd/pyenv-sync"
require "cmd/shared_examples/args_parse"

RSpec.describe Homebrew::Cmd::PyenvSync do
  it_behaves_like "parseable arguments"
  it_behaves_like "a documented command", "pyenv-sync"

  describe "#run" do
    sig { returns(Pathname) }
    let(:pyenv_root) { mktmpdir }

    sig { returns(Pathname) }
    def pyenv_versions = pyenv_root/"versions"

    sig { params(version: String).returns(Pathname) }
    def python_keg(version)
      keg = HOMEBREW_CELLAR/"python@3.11"/version
      (keg/"bin").mkpath
      keg
    end

    sig { returns(T::Hash[String, Pathname]) }
    def synced_versions
      described_class.new([]).run
      pyenv_versions.children.select(&:symlink?).to_h { |link| [link.basename.to_s, link.readlink] }
    end

    before { ENV["HOMEBREW_PYENV_ROOT"] = pyenv_root.to_s }

    it "links every patch version up to the installed one to its keg" do
      keg = python_keg("3.11.2")

      expect(synced_versions).to eq({ "3.11.0" => keg, "3.11.1" => keg, "3.11.2" => keg })
    end

    it "only links the installed patch version when syncing strictly" do
      ENV["HOMEBREW_ENV_SYNC_STRICT"] = "1"
      keg = python_keg("3.11.2")

      expect(synced_versions).to eq({ "3.11.2" => keg })
    end

    it "links to ~/.pyenv by default" do
      ENV.delete("HOMEBREW_PYENV_ROOT")
      allow(Dir).to receive(:home).and_return(pyenv_root.to_s)
      keg = python_keg("3.11.0")
      described_class.new([]).run

      expect((pyenv_root/".pyenv/versions/3.11.0").readlink).to eq(keg)
    end

    it "links unversioned executables to those of the minor version" do
      keg = python_keg("3.11.0")
      described_class.new([]).run
      synced_bin = pyenv_versions/"3.11.0/bin"

      expect((keg/"bin").children.to_h { |link| [link.basename.to_s, link.readlink] }).to eq({
        "idle3"   => synced_bin/"idle3.11",
        "pip3"    => synced_bin/"pip3.11",
        "pydoc3"  => synced_bin/"pydoc3.11",
        "python3" => synced_bin/"python3.11",
        "wheel3"  => synced_bin/"wheel3.11",
      })
    end

    it "keeps existing user installations" do
      (pyenv_versions/"3.11.0").mkpath
      keg = python_keg("3.11.1")

      expect(synced_versions).to eq({ "3.11.1" => keg })
    end

    it "keeps existing unversioned executables", :aggregate_failures do
      keg = python_keg("3.11.0")
      FileUtils.touch keg/"bin/python3"
      described_class.new([]).run

      expect(keg/"bin/python3").not_to be_a_symlink
      expect(keg/"bin/pip3").to be_a_symlink
    end

    it "warns when an unversioned executable cannot be linked" do
      keg = python_keg("3.11.0")
      (keg/"bin").rmdir

      expect { described_class.new([]).run }
        .to output(%r{Warning: Failed to link #{pyenv_versions}/3\.11\.0/bin/python3\.11 to}).to_stderr
    end

    it "removes links to versions that are no longer installed" do
      pyenv_versions.mkpath
      FileUtils.ln_s HOMEBREW_CELLAR/"python@3.10/3.10.0", pyenv_versions/"3.10.0"
      keg = python_keg("3.11.0")

      expect(synced_versions).to eq({ "3.11.0" => keg })
    end

    it "removes its lock once it has finished" do
      described_class.new([]).run

      expect(pyenv_root.children).to eq([pyenv_versions])
    end

    it "does nothing while another sync is running" do
      FileUtils.touch pyenv_root/".pyenv_sync_running"
      python_keg("3.11.0")
      described_class.new([]).run

      expect(pyenv_versions).not_to exist
    end
  end
end
