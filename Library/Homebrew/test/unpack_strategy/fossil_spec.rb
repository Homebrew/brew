# typed: strict
# frozen_string_literal: true

require "unpack_strategy"

RSpec.describe UnpackStrategy::Fossil do
  sig { returns(Pathname) }
  let(:path) { mktmpdir/"repo.fossil" }

  before { path.binwrite("SQLite format 3\0") }

  describe "::can_extract?" do
    sig { params(view_count: String).void }
    def stub_artifact_view_count(view_count)
      query = "select count(*) from sqlite_master where type = 'view' and name = 'artifact'"
      allow(SystemCommand).to receive(:run)
        .with("sqlite3", hash_including(args: [path, query]))
        .and_return(instance_double(SystemCommand::Result, stdout: view_count))
    end

    it "accepts an SQLite database with an artifact view" do
      stub_artifact_view_count("1\n")

      expect(described_class.can_extract?(UnpackStrategy::Path.new(path))).to be true
    end

    it "rejects an SQLite database without an artifact view" do
      stub_artifact_view_count("0\n")

      expect(described_class.can_extract?(UnpackStrategy::Path.new(path))).to be false
    end
  end

  describe "#extract" do
    sig { returns(Pathname) }
    let(:unpack_dir) { mktmpdir }

    sig { params(args: T.any(String, Pathname)).void }
    def expect_fossil(*args)
      expect(SystemCommand).to receive(:run)
        .with("fossil", hash_including(
                          args:,
                          chdir: unpack_dir,
                          env:   { "PATH" => a_string_starting_with("#{HOMEBREW_PREFIX}/opt/fossil/bin:") },
                        )).and_return(instance_double(SystemCommand::Result))
    end

    it "opens the repository in the unpack directory" do
      expect_fossil("open", path)

      described_class.new(path).extract(to: unpack_dir)
    end

    it "opens the repository at the given revision" do
      expect_fossil("open", path, "v1.0")

      described_class.new(path, ref_type: :tag, ref: "v1.0").extract(to: unpack_dir)
    end
  end
end
