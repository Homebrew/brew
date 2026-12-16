# typed: true
# frozen_string_literal: true

RSpec.describe Cask::Artifact::GeneratedScript, :cask do
  let(:cask) do
    Cask::Cask.new("with-generated-script") do
      version "1.2.3"
      sha256 :no_check
      url "file://#{TEST_FIXTURE_DIR}/cask/container.zip"

      generated_script "installer.sh", content: <<~SH
        #!/bin/sh
        echo installed
      SH
    end
  end
  let(:artifact) { cask.artifacts.find { |candidate| candidate.is_a?(described_class) } }
  let(:path) { cask.staged_path/"installer.sh" }

  after { FileUtils.rm_rf cask.staged_path }

  it "writes an executable for another artifact to run" do
    artifact.install_phase

    expect(path).to exist.and be_executable.and have_attributes(read: "#!/bin/sh\necho installed\n")
  end

  it "serialises the script definition" do
    expect(artifact.to_args).to eq([
      "installer.sh",
      { content: "#!/bin/sh\necho installed\n" },
    ])
  end

  test_each(["/tmp/installer.sh", "../installer.sh"]) do |script_path|
    context "with a script at #{script_path}" do
      let(:invalid_cask) do
        Cask::Cask.new("with-outside-generated-script") do
          version "1.2.3"
          sha256 :no_check
          url "file://#{TEST_FIXTURE_DIR}/cask/container.zip"

          generated_script script_path, content: "#!/bin/sh\n"
        end
      end

      it "rejects paths outside the staged cask" do
        expect { invalid_cask }.to raise_error(Cask::CaskInvalidError, /within the staged cask/)
      end
    end
  end

  it "rejects a symlinked destination" do
    cask.staged_path.mkpath
    path.make_symlink(mktmpdir/"outside.sh")

    expect { artifact.install_phase }.to raise_error(Cask::CaskInvalidError, /symlink/)
  end

  it "rejects symlinked path components" do
    cask.staged_path.mkpath
    (cask.staged_path/"linked").make_symlink(mktmpdir)
    linked_artifact = described_class.from_args(cask, "linked/installer.sh", content: "#!/bin/sh\n")

    expect { linked_artifact.install_phase }.to raise_error(Cask::CaskInvalidError, /symlink/)
  end
end
