# typed: true
# frozen_string_literal: true

RSpec.describe Cask::Artifact::Binary, :cask do
  let(:cask) do
    cask = Cask::CaskLoader.from_path(cask_path("with-binary"))
    InstallHelper.install_without_artifacts(cask)
    cask
  end
  let(:artifacts) { cask.artifacts.grep(described_class) }
  let(:binarydir) { cask.config.binarydir }
  let(:expected_path) { binarydir.join("binary") }

  before do
    binarydir.mkpath
  end

  after do
    FileUtils.rm_f expected_path
    FileUtils.rmdir binarydir
  end

  context "when --no-binaries is specified" do
    let(:cask) do
      Cask::CaskLoader.from_path(cask_path("with-binary"))
    end

    it "doesn't link the binary when --no-binaries is specified" do
      Cask::Installer.new(cask, binaries: false).install
      expect(expected_path).not_to exist
    end
  end

  it "links the binary to the proper directory" do
    artifacts.each do |artifact|
      artifact.install_phase(command: NeverSudoSystemCommand, force: false)
    end

    expect(expected_path).to be_a_symlink.and have_attributes(readlink: exist)
  end

  context "when the binary is not executable" do
    let(:cask) do
      cask = Cask::CaskLoader.from_path(cask_path("with-non-executable-binary"))
      InstallHelper.install_without_artifacts(cask)
      cask
    end

    let(:expected_path) { cask.config.binarydir.join("naked_non_executable") }

    it "makes the binary executable", :aggregate_failures do
      expect(FileUtils).to receive(:chmod)
        .with("+x", cask.staged_path.join("naked_non_executable"))
        .and_call_original

      artifacts.each do |artifact|
        artifact.install_phase(command: NeverSudoSystemCommand, force: false)
      end

      expect(expected_path).to be_a_symlink
      expect(expected_path.readlink).to be_executable
    end

    it "makes a read-only binary executable through the command", :aggregate_failures do
      source = cask.staged_path.join("naked_non_executable")
      FileUtils.chmod 0444, source
      allow(NeverSudoSystemCommand).to receive(:run!).and_call_original

      expect(NeverSudoSystemCommand).to receive(:run!)
        .with("chmod", args: ["+x", source], sudo: nil)
        .and_call_original

      artifacts.each { |artifact| artifact.install_phase(command: NeverSudoSystemCommand, force: false) }

      expect(source).to be_executable
    end
  end

  it "avoids clobbering an existing binary by linking over it", :aggregate_failures do
    FileUtils.touch expected_path

    expect do
      artifacts.each do |artifact|
        artifact.install_phase(command: NeverSudoSystemCommand, force: false)
      end
    end.to raise_error(Cask::CaskError)

    expect(expected_path).not_to be :symlink?
  end

  it "avoids clobbering an existing symlink", :aggregate_failures do
    expected_path.make_symlink("/tmp")

    expect do
      artifacts.each do |artifact|
        artifact.install_phase(command: NeverSudoSystemCommand, force: false)
      end
    end.to raise_error(Cask::CaskError)

    expect(File.readlink(expected_path)).to eq("/tmp")
  end

  it "skips linking when the target is already a symlink to the source", :aggregate_failures do
    artifact = artifacts.first
    expected_path.make_symlink(artifact.source)

    expect { artifact.install_phase(command: NeverSudoSystemCommand, force: false) }
      .to output(/is already linked/).to_stdout

    expect(expected_path.readlink).to eq(artifact.source)
  end

  it "raises a clean error when the target symlink cannot be resolved" do
    artifact = artifacts.first
    expected_path.make_symlink(binarydir)
    allow(artifact.target).to receive(:realpath).and_raise(Errno::EACCES)

    expect { artifact.install_phase(command: NeverSudoSystemCommand, force: false) }
      .to raise_error(Cask::CaskError, /already a Binary/)
  end

  it "creates parent directory if it doesn't exist", :every_os do
    FileUtils.rmdir binarydir

    artifacts.each do |artifact|
      artifact.install_phase(command: NeverSudoSystemCommand, force: false)
    end

    expect(expected_path.exist?).to be true
  end

  it "replaces a link to another version of the cask when forced", :aggregate_failures do
    old_binary = cask.caskroom_path/"1.2.2/binary"
    old_binary.dirname.mkpath
    FileUtils.touch old_binary
    expected_path.make_symlink(old_binary)
    artifact = artifacts.first

    expect { artifact.install_phase(command: NeverSudoSystemCommand, force: true) }
      .to output(/already a Binary at '#{expected_path}'; overwriting\.$/).to_stderr
    expect(expected_path.readlink).to eq(artifact.source)
  end

  it "only lists an existing target it would overwrite in a dry run", :aggregate_failures do
    FileUtils.touch expected_path

    expect { artifacts.first.install_phase(command: NeverSudoSystemCommand, overwrite: true, dry_run: true) }
      .to output("#{expected_path}\n").to_stdout
    expect(expected_path).not_to be_a_symlink
  end

  it "only lists the link it would remove in a dry run", :aggregate_failures do
    artifact = artifacts.first
    artifact.install_phase(command: NeverSudoSystemCommand)

    expect { artifact.uninstall_phase(command: NeverSudoSystemCommand, dry_run: true) }
      .to output("#{expected_path}\n").to_stdout
    expect(expected_path).to be_a_symlink
  end

  describe ".english_description" do
    it "labels the artifact as binary symlinks" do
      expect(described_class.english_description).to eq("Binary Symlinks")
    end
  end

  describe "#summarize_installed" do
    let(:artifact) { artifacts.first }

    it "shows where a linked binary points and how large it is" do
      artifact.install_phase(command: NeverSudoSystemCommand)

      expect(artifact.summarize_installed)
        .to eq("#{expected_path} -> #{artifact.source} (#{artifact.source.abv})")
    end

    it "reports a link to a missing binary as broken" do
      expected_path.make_symlink(binarydir/"missing")

      expect(artifact.summarize_installed)
        .to eq(Formatter.error("#{expected_path} -> #{binarydir}/missing", label: "Broken Link"))
    end

    it "reports a binary that is not linked as broken" do
      expect(artifact.summarize_installed).to eq(Formatter.error(expected_path.to_s, label: "Broken Link"))
    end
  end

  context "when the binary is inside an app package" do
    let(:cask) do
      cask = Cask::CaskLoader.from_path(cask_path("with-embedded-binary"))
      InstallHelper.install_without_artifacts(cask)
      cask
    end

    it "links the binary to the proper directory" do
      cask.artifacts.grep(Cask::Artifact::App).each do |artifact|
        artifact.install_phase(command: NeverSudoSystemCommand, force: false)
      end
      artifacts.each do |artifact|
        artifact.install_phase(command: NeverSudoSystemCommand, force: false)
      end

      expect(expected_path).to be_a_symlink.and have_attributes(readlink: exist)
    end
  end
end
