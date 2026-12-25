# typed: strict
# frozen_string_literal: true

require "formula"
require "cask/cask_loader"

RSpec.describe Formulary, :no_api do
  it "restricts explicit formula tap paths to registered formula files" do
    path = write_test_file(CoreTap.instance.path/"payload.rb", 'raise "Unregistered formula evaluated"')

    expect { described_class.from_tap_path(path) }.to raise_error(FormulaUnavailableError)
  ensure
    path&.unlink
  end

  it "restricts explicit cask tap paths to registered cask files" do
    path = CoreCaskTap.instance.path/"payload.rb"
    path.dirname.mkpath
    path.write 'raise "Unregistered cask evaluated"'

    expect { Cask::CaskLoader.from_tap_path(path) }.to raise_error(Cask::CaskUnavailableError)
  end

  context "with a tap audit for formulae" do
    sig { returns(Pathname) }
    let(:path) { CoreTap.instance.new_formula_path("path-loading") }

    before do
      path.dirname.mkpath
      path.write <<~RUBY
        class PathLoading < Formula
          url "https://example.com/path-loading-1.0.tar.gz"
        end
      RUBY

      (path.dirname/"path-loading").mkpath
      (path.dirname/"path-loading/nested.rb").write 'raise "Unselected formula evaluated"'
    end

    it "loads registered formula files" do
      allow(CoreTap.instance.formula_files).to receive(:include?).and_raise("Linear formula search")
      allow(CoreTap.instance.formula_files).to receive(:sort_by).and_raise("Repeated formula sort")

      expect(described_class.from_tap_path(path).name).to eq("path-loading")
    end
  end

  context "with a tap audit for casks" do
    sig { returns(Pathname) }
    let(:path) { CoreCaskTap.instance.new_cask_path("path-loading") }

    before do
      path.dirname.mkpath
      path.write <<~RUBY
        cask "path-loading" do
          version "1.0"
          sha256 :no_check
          url "https://example.com/path-loading-1.0.zip"
        end
      RUBY

      (path.dirname/"path-loading").mkpath
      (path.dirname/"path-loading/nested.rb").write 'raise "Unselected cask evaluated"'
    end

    it "loads registered cask files" do
      allow(CoreCaskTap.instance.cask_files).to receive(:include?).and_raise("Linear cask search")
      allow(CoreCaskTap.instance.cask_files).to receive(:sort_by).and_raise("Repeated cask sort")

      expect(Cask::CaskLoader.from_tap_path(path).token).to eq("path-loading")
    end
  end

  context "with a symlinked CI checkout" do
    sig { returns(Tap) }
    let(:test_tap) { Tap.fetch("homebrew", "path-loading") }

    before do
      test_tap.path.parent.mkpath
      test_tap.path.make_symlink(mktmpdir)
    end

    after { test_tap.path.unlink }

    it "loads registered formula and cask files" do
      formula_path = write_test_file(test_tap.path.realpath/"Formula/path-loading.rb", <<~RUBY)
        class PathLoading < Formula
          url "https://example.com/path-loading-1.0.tar.gz"
        end
      RUBY
      cask_path = write_test_file(test_tap.path.realpath/"Casks/path-loading.rb", <<~RUBY)
        cask "path-loading" do
          version "1.0"
          sha256 :no_check
          url "https://example.com/path-loading-1.0.zip"
        end
      RUBY

      allow(CoreTap.instance).to receive(:formula_files).and_raise("Scanned an unrelated tap")
      allow(CoreCaskTap.instance).to receive(:cask_files).and_raise("Scanned an unrelated tap")

      expect([
        described_class.from_tap_path(formula_path).full_name,
        Cask::CaskLoader.from_tap_path(cask_path).full_name,
      ]).to eq(["#{test_tap}/path-loading", "#{test_tap}/path-loading"])
    end
  end

  it "loads an explicitly selected formula despite the implicit path policy" do
    ENV["HOMEBREW_FORBID_PACKAGES_FROM_PATHS"] = "1"
    path = mktmpdir/"path-loading.rb"
    path.write <<~RUBY
      class PathLoading < Formula
        url "https://example.com/path-loading-1.0.tar.gz"
      end
    RUBY

    expect(described_class.from_path(path).name).to eq("path-loading")
  end

  it "resolves an explicitly selected source file" do
    path = mktmpdir/"path-loading.rb"
    path.write <<~RUBY
      class PathLoading < Formula
        url "https://example.com/path-loading-1.0.tar.gz"
      end
    RUBY

    expect(described_class.resolve_from_path(path).version.to_s).to eq("1.0")
  end

  it "loads explicitly supplied cask source" do
    expect(Cask::CaskLoader.from_content(<<~RUBY).token).to eq("path-loading")
      cask "path-loading" do
        version "1.0"
        sha256 :no_check
        url "https://example.com/path-loading-1.0.zip"
      end
    RUBY
  end

  it "loads an explicitly selected bottle without guessing its missing tap" do
    ENV["HOMEBREW_FORBID_PACKAGES_FROM_PATHS"] = "1"
    allow(Utils::Bottles).to receive(:formula_contents).and_return <<~RUBY
      class TestballBottle < Formula
        url "https://example.com/testball_bottle-0.1.tar.gz"
      end
    RUBY

    expect(described_class.from_bottle(
             TEST_FIXTURE_DIR/"bottles/testball_bottle-0.1.#{Utils::Bottles.tag}.bottle.tar.gz",
           )).to be_a(Formula).and have_attributes(tap: nil)
  end
end
