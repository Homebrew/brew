# typed: true
# frozen_string_literal: true

require "cask/utils/trash"

RSpec.describe Cask::Utils::Trash do
  describe "::trash" do
    it "trashes nothing when given no paths", :every_os do
      expect(described_class.trash).to eq([[], []])
    end
  end

  describe "::trash", :needs_macos do
    let(:path) { Pathname("/tmp/example") }
    let(:trashed_path) { "/Users/example/.Trash/example" }

    it "uses the Foundation trash implementation by default", :aggregate_failures do
      expect(MacOS::FFI::Foundation).to receive(:trash_paths).with([path.to_s]).and_return([[trashed_path], []])

      with_env(HOMEBREW_DEVELOPER: nil) do
        expect(described_class.trash(path)).to eq([[trashed_path], []])
      end
    end

    it "retries untrashable paths after gaining permissions", :aggregate_failures do
      expect(MacOS::FFI::Foundation).to receive(:trash_paths).with([path.to_s]).and_return([[], [path.to_s]])
      expect(Cask::Utils).to receive(:gain_permissions).with(path, ["-R"], SystemCommand).and_yield
      expect(MacOS::FFI::Foundation).to receive(:trash_item).with(path.to_s).and_return(trashed_path)

      with_env(HOMEBREW_DEVELOPER: nil) { expect(described_class.trash(path)).to eq([[trashed_path], []]) }
    end
  end

  describe "::freedesktop_trash" do
    let(:xdg_data_home) { mktmpdir/"xdg-data" }
    let(:trash_path) { xdg_data_home/"Trash" }
    let(:files_path) { trash_path/"files" }
    let(:info_path) { trash_path/"info" }
    let(:path) { mktmpdir/"folder with spaces"/"example file.txt" }

    before do
      ENV["XDG_DATA_HOME"] = xdg_data_home.to_s
    end

    it "moves files into the XDG trash and writes a trashinfo file", :aggregate_failures do
      write_test_file(path, "example")
      allow(Time).to receive(:now).and_return(Time.local(2026, 4, 25, 13, 14, 15))

      trashed, untrashable = described_class.freedesktop_trash(path)

      expect(path).not_to exist
      expect(trashed).to eq([path.to_s])
      expect(untrashable).to be_empty
      expect((files_path/"example file.txt").read).to eq("example")
      expect((info_path/"example file.txt.trashinfo").read).to eq(<<~EOS)
        [Trash Info]
        Path=#{URI::DEFAULT_PARSER.escape(path.to_s)}
        DeletionDate=2026-04-25T13:14:15
      EOS
    end

    it "reports a missing file as untrashable without leaving a trashinfo file behind", :aggregate_failures do
      expect(described_class.freedesktop_trash(path)).to eq([[], [path.to_s]])
      expect(info_path.children).to be_empty
    end

    it "adds a numeric suffix when the trash already holds a file with the same name", :aggregate_failures do
      other_path = mktmpdir/"example file.txt"
      write_test_file(path, "first")
      write_test_file(other_path, "second")

      described_class.freedesktop_trash(path, other_path)

      expect((files_path/"example file.txt.1").read).to eq("second")
      expect((info_path/"example file.txt.1.trashinfo").read)
        .to include("Path=#{URI::DEFAULT_PARSER.escape(other_path.to_s)}\n")
    end

    it "skips a name that only has a leftover trashinfo file", :aggregate_failures do
      write_test_file(path, "example")
      write_test_file(info_path/"example file.txt.trashinfo", "leftover")

      described_class.freedesktop_trash(path)

      expect((files_path/"example file.txt.1").read).to eq("example")
      expect((info_path/"example file.txt.trashinfo").read).to eq("leftover")
    end
  end
end
