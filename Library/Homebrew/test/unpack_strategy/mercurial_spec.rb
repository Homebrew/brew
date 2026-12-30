# typed: true
# frozen_string_literal: true

require_relative "shared_examples"

RSpec.describe UnpackStrategy::Mercurial do
  subject(:path) { repo }

  let(:repo) do
    mktmpdir.tap do |repo|
      (repo/".hg").mkpath
    end
  end

  include_examples "UnpackStrategy::detect"

  describe "#extract" do
    it "archives the repository's files with hg from the mercurial formula" do
      unpack_dir = mktmpdir
      expect(SystemCommand).to receive(:run)
        .with("hg", hash_including(
                      args: ["--cwd", repo, "archive", "--subrepos", "-y", "-t", "files", unpack_dir],
                      env:  { "PATH" => a_string_starting_with("#{HOMEBREW_PREFIX}/opt/mercurial/bin:") },
                    )).and_return(instance_double(SystemCommand::Result))

      described_class.new(repo).extract(to: unpack_dir)
    end
  end
end
