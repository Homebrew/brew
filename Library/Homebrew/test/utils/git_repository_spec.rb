# typed: true
# frozen_string_literal: true

require "utils/git_repository"

RSpec.describe Utils do
  let(:commit_message) { "File added" }
  let(:branch_name) { "test-branch" }
  let(:head_revision) { HOMEBREW_CACHE.cd { Utils.popen_read("git", "rev-parse", "HEAD", err: :err).chomp } }
  let(:short_head_revision) do
    HOMEBREW_CACHE.cd { Utils.popen_read("git", "rev-parse", "--short", "HEAD", err: :err).chomp }
  end

  shared_examples "git_repository helper function" do |method_name|
    context "when directory is not a Git repository" do
      it "returns nil if `safe` parameter is `false`" do
        expect(described_class.public_send(method_name, TEST_TMPDIR, safe: false)).to be_nil
      end

      it "raises an error if `safe` parameter is `true`" do
        expect { described_class.public_send(method_name, TEST_TMPDIR, safe: true) }
          .to raise_error("Not a Git repository: #{TEST_TMPDIR}")
      end
    end

    context "when Git is unavailable" do
      before do
        allow(Utils::Git).to receive(:available?).and_return(false)
      end

      it "returns nil if `safe` parameter is `false`" do
        expect(described_class.public_send(method_name, HOMEBREW_CACHE, safe: false)).to be_nil
      end

      it "raises an error if `safe` parameter is `true`" do
        expect { described_class.public_send(method_name, HOMEBREW_CACHE, safe: true) }
          .to raise_error("Git is unavailable")
      end
    end
  end

  before do
    HOMEBREW_CACHE.cd do
      system "git", "init"
      Pathname("README.md").write("README")
      system "git", "add", "README.md"
      system "git", "commit", "-m", commit_message
      system "git", "checkout", "-b", branch_name
    end
  end

  describe "::git_head" do
    it "returns the revision at HEAD", :aggregate_failures do
      expect(described_class.git_head(HOMEBREW_CACHE)).to eq(head_revision)
      expect(described_class.git_head(HOMEBREW_CACHE, length: 5)).to eq(head_revision[0...5])
    end

    it "uses the current directory when no path is provided", :aggregate_failures do
      HOMEBREW_CACHE.cd do
        expect(described_class.git_head).to eq(head_revision)
        expect(described_class.git_head(length: 5)).to eq(head_revision[0...5])
      end
    end

    include_examples "git_repository helper function", :git_head
  end

  describe "::git_short_head" do
    it "returns the short revision at HEAD", :aggregate_failures do
      expect(described_class.git_short_head(HOMEBREW_CACHE)).to eq(short_head_revision)
      expect(described_class.git_short_head(HOMEBREW_CACHE, length: 5)).to eq(head_revision[0...5])
    end

    it "uses the current directory when no path is provided", :aggregate_failures do
      HOMEBREW_CACHE.cd do
        expect(described_class.git_short_head).to eq(short_head_revision)
        expect(described_class.git_short_head(length: 5)).to eq(head_revision[0...5])
      end
    end

    include_examples "git_repository helper function", :git_short_head
  end

  describe "::git_branch" do
    include_examples "git_repository helper function", :git_branch

    it "returns the current Git branch", :aggregate_failures do
      expect(described_class.git_branch(HOMEBREW_CACHE)).to eq(branch_name)
      HOMEBREW_CACHE.cd do
        expect(described_class.git_branch).to eq(branch_name)
      end
    end
  end
end
