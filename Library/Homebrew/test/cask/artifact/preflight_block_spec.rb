# typed: strict
# frozen_string_literal: true

RSpec.describe Cask::Artifact::PreflightBlock, :cask do
  before do
    ENV["HOMEBREW_DEVELOPER"] = nil
    Homebrew.raise_deprecation_exceptions = false
  end

  describe "install_phase" do
    sig { returns([T::Boolean, T.nilable(Cask::DSL::Preflight)]) }
    let(:block_call) do
      called = T.let(false, T::Boolean)
      yielded_arg = T.let(nil, T.nilable(Cask::DSL::Preflight))

      cask = Cask::Cask.new("with-preflight") do
        preflight do |c|
          called = true
          yielded_arg = c
        end
      end

      cask.artifacts.grep(described_class).each do |artifact|
        artifact.install_phase(command: NeverSudoSystemCommand, force: false)
      end
      [called, yielded_arg]
    end

    it "calls the specified block before installing, passing a Cask mini-dsl" do
      expect(block_call).to match([be(true), be_a(Cask::DSL::Preflight)])
    end
  end

  describe "uninstall_phase" do
    sig { returns([T::Boolean, T.nilable(Cask::DSL::UninstallPreflight)]) }
    let(:block_call) do
      called = T.let(false, T::Boolean)
      yielded_arg = T.let(nil, T.nilable(Cask::DSL::UninstallPreflight))

      cask = Cask::Cask.new("with-uninstall-preflight") do
        uninstall_preflight do |c|
          called = true
          yielded_arg = c
        end
      end

      cask.artifacts.grep(described_class).each do |artifact|
        artifact.uninstall_phase(command: NeverSudoSystemCommand, force: false)
      end
      [called, yielded_arg]
    end

    it "calls the specified block before uninstalling, passing a Cask mini-dsl" do
      expect(block_call).to match([be(true), be_a(Cask::DSL::UninstallPreflight)])
    end
  end
end
