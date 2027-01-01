# typed: strict
# frozen_string_literal: true

require "cmd/--cache"
require "cmd/shared_examples/args_parse"

RSpec.describe Homebrew::Cmd::Cache, :cask do
  it_behaves_like "parseable arguments"

  context "for a given Formula" do
    before do
      write_test_file(CoreTap.instance.new_formula_path("testball"), <<~RUBY)
        class Testball < Formula
          url "file://#{TEST_FIXTURE_DIR}/tarballs/testball-0.1.tbz"
        end
      RUBY
    end

    it "prints all cache files", :every_os do
      expect { described_class.new(["--formula", "testball"]).run }
        .to output(%r{#{HOMEBREW_CACHE}/downloads/[\da-f]{64}--testball-}o).to_stdout
        .and not_to_output.to_stderr
    end

    it "reloads a formula from the API by name", :aggregate_failures do
      cmd = described_class.new(["--formula", "testball"])
      api_formula = Formulary.factory("testball")
      allow(api_formula).to receive(:loaded_from_api?).and_return(true)
      allow(cmd.args.named).to receive(:to_formulae_and_casks).and_return([api_formula])

      expect(Formulary).to receive(:factory).with("testball").and_call_original
      expect { cmd.run }.to output(%r{#{HOMEBREW_CACHE}/downloads/[\da-f]{64}--testball-}o).to_stdout
    end

    it "warns that there is no head with --HEAD" do
      expect { described_class.new(["--formula", "--HEAD", "testball"]).run }
        .to output("Warning: No head is defined for testball.\n").to_stderr
        .and not_to_output.to_stdout
    end
  end

  context "for a bottled Formula with a head" do
    before do
      path = CoreTap.instance.new_formula_path("bottled")
      path.dirname.mkpath
      path.write <<~RUBY
        class Bottled < Formula
          url "https://brew.sh/bottled-1.0.tar.gz"
          head "https://github.com/Homebrew/brew.git", branch: "main"

          bottle do
            sha256 arm64_linux: "d7b9f4e8bf83608b71fe958a99f19f2e5e68bb2582965d32e41759c24f1aef97"
          end
        end
      RUBY
    end

    it "prints the cache file of the bottle for the given platform" do
      expect { described_class.new(["--formula", "--os=linux", "--arch=arm", "bottled"]).run }
        .to output(
          %r{\A#{HOMEBREW_CACHE}/downloads/[\da-f]{64}--bottled--1\.0\.arm64_linux\.bottle\.tar\.gz\n\z}o,
        ).to_stdout
        .and not_to_output.to_stderr
    end

    it "warns when there is no bottle for the given platform" do
      expect { described_class.new(["--formula", "--os=linux", "--arch=intel", "bottled"]).run }
        .to output("Warning: Bottle for tag :x86_64_linux is unavailable.\n").to_stderr
        .and not_to_output.to_stdout
    end

    it "prints where the head is cloned with --HEAD" do
      expect { described_class.new(["--formula", "--HEAD", "bottled"]).run }
        .to output("#{HOMEBREW_CACHE}/bottled--git\n").to_stdout
        .and not_to_output.to_stderr
    end
  end

  it "prints the cache directory without arguments" do
    expect { described_class.new([]).run }.to output("#{HOMEBREW_CACHE}\n").to_stdout
  end

  it "prints the cache files for a given Cask" do
    expect { described_class.new(["--cask", "local-caffeine"]).run }
      .to output(%r{#{HOMEBREW_CACHE}/downloads/[\da-f]{64}--caffeine\.zip}o).to_stdout
      .and not_to_output.to_stderr
  end

  it "prints the cache file for a source Cask without an installable artifact" do
    expect { described_class.new(["--cask", "naked-executable"]).run }
      .to output(%r{#{HOMEBREW_CACHE}/downloads/[\da-f]{64}--naked_executable\n}o).to_stdout
      .and not_to_output.to_stderr
  end

  it "prints the cache file for a given Cask on the given operating system" do
    expect { described_class.new(["--cask", "--os=linux", "on-linux-blocks"]).run }
      .to output(%r{#{HOMEBREW_CACHE}/downloads/[\da-f]{64}--caffeine-linux\.zip}o).to_stdout
      .and not_to_output.to_stderr
  end

  it "warns for a given Cask that does not support the given operating system" do
    expect do
      described_class.new(["--cask", "--os=linux", "--arch=arm", "with-depends-on-macos-bare"]).run
    end
      .to output("Warning: Cask with-depends-on-macos-bare is not supported on os linux and arch arm\n").to_stderr
      .and not_to_output.to_stdout
  end

  it "warns for a given Cask that does not support the given architecture" do
    expect { described_class.new(["--cask", "--arch=intel", "depends-on-arch-arm64"]).run }
      .to output(/is not supported on os \w+ and arch intel\n/).to_stderr
      .and not_to_output.to_stdout
  end

  it "warns for a Linux-only Cask with `--os=macos`" do
    expect do
      described_class.new(["--cask", "--os=macos", "--arch=arm", "with-depends-on-linux-bare"]).run
    end
      .to output(/is not supported on os macos and arch arm\n/).to_stderr
      .and not_to_output.to_stdout
  end

  context "with an API Cask" do
    before do
      api_cask = Cask::Cask.new("api-cask", loaded_from_api: true) do
        version "1.2.3"
        sha256 "67cdb8a4a4d0e4f5f8c1f0b3b7f1c4d8e2a6b9c0d1e2f3a4b5c6d7e8f9a0b1c2"
        url "https://brew.sh/api-cask-1.2.3.zip"
        app "Api.app"
      end
      allow(Cask::CaskLoader).to receive(:load).and_return(api_cask)
    end

    around do |example|
      Homebrew::SimulateSystem.with(os: :sequoia, arch: :arm) { example.run }
    end

    it "only shows the current platform" do
      expect { described_class.new(["--cask", "--os=all", "api-cask"]).run }
        .to output(%r{\A#{HOMEBREW_CACHE}/downloads/[\da-f]{64}--api-cask-1\.2\.3\.zip\n\z}o).to_stdout
        .and output(/\AWarning: Cask api-cask was loaded from the API; only showing .*\n\z/).to_stderr
    end
  end

  context "with a formula and cask" do
    sig { returns(Regexp) }
    let(:downloads) do
      %r{
        #{HOMEBREW_CACHE}/downloads/[\da-f]{64}--testball-.*\n
        #{HOMEBREW_CACHE}/downloads/[\da-f]{64}--caffeine\.zip
      }xo
    end

    it "prints their cache files", :integration_test do
      setup_test_formula "testball"
      expect { brew "--cache", "testball", "local-caffeine" }
        .to output(downloads).to_stdout.and not_to_output.to_stderr.and be_a_success
    end
  end
end
