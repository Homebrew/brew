# typed: strict
# frozen_string_literal: true

RSpec.describe Cask::Artifact::KeyboardLayout, :cask, :needs_macos do
  sig { returns(Cask::Artifact::KeyboardLayout) }
  subject(:artifact) { described_class.new(Cask::CaskLoader.from_path(cask_path("basic-cask")), "Fancy.bundle") }

  # Copies backups for real and rejects any other command that an example does not expect.
  sig { returns(T.class_of(SystemCommand)) }
  let(:command) do
    class_double(SystemCommand).tap do |fake|
      allow(fake).to receive(:run!).with("/bin/cp", any_args) do |*args, **options|
        NeverSudoSystemCommand.run!(*args, **options)
      end
    end
  end

  sig { void }
  def expect_cache_removal
    expect(command).to receive(:run!).with(
      "/bin/rm",
      args: ["-f", "--", "/System/Library/Caches/com.apple.IntlDataCache.le*"], sudo: true, sudo_as_root: true,
    )
  end

  describe "#install_phase" do
    it "moves the layout and clears the keyboard layout cache", :aggregate_failures do
      FileUtils.touch artifact.source.tap { |source| source.dirname.mkpath }
      expect_cache_removal

      artifact.install_phase(command:)

      expect(artifact.target).to be_a_file
    end
  end

  describe "#uninstall_phase" do
    it "moves the layout back and clears the keyboard layout cache", :aggregate_failures do
      FileUtils.touch artifact.target
      expect_cache_removal

      artifact.uninstall_phase(command:)

      expect(artifact.source).to be_a_file
    end
  end
end
