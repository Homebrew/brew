# typed: strict
# frozen_string_literal: true

RSpec.describe Cask::Artifact::Qlplugin, :cask, :needs_macos do
  sig { returns(Cask::Artifact::Qlplugin) }
  subject(:artifact) { described_class.new(Cask::CaskLoader.from_path(cask_path("basic-cask")), "Fancy.qlgenerator") }

  # Copies backups for real and rejects any other command that an example does not expect.
  sig { returns(T.class_of(SystemCommand)) }
  let(:command) do
    class_double(SystemCommand).tap do |fake|
      allow(fake).to receive(:run!).with("/bin/cp", any_args) do |*args, **options|
        NeverSudoSystemCommand.run!(*args, **options)
      end
    end
  end

  describe "#install_phase" do
    it "moves the plugin and reloads Quick Look", :aggregate_failures do
      FileUtils.touch artifact.source.tap { |source| source.dirname.mkpath }
      expect(command).to receive(:run!).with("/usr/bin/qlmanage", args: ["-r"])

      artifact.install_phase(command:)

      expect(artifact.target).to be_a_file
    end
  end

  describe "#uninstall_phase" do
    it "moves the plugin back and reloads Quick Look", :aggregate_failures do
      FileUtils.touch artifact.target
      expect(command).to receive(:run!).with("/usr/bin/qlmanage", args: ["-r"])

      artifact.uninstall_phase(command:)

      expect(artifact.source).to be_a_file
    end
  end
end
