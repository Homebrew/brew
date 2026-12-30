# typed: true
# frozen_string_literal: true

require "system_command"

require_relative "shared_examples"

RSpec.describe UnpackStrategy::Subversion do
  context "with a working copy", :needs_svnadmin do
    subject(:path) { working_copy }

    let(:repo) { mktmpdir }
    let(:working_copy) { mktmpdir }

    before do
      SystemCommand.safe_system "svnadmin", "create", repo
      SystemCommand.safe_system "svn", "checkout", "file://#{repo}", working_copy

      FileUtils.touch working_copy/"test"
      system "svn", "add", working_copy/"test"
      system "svn", "commit", working_copy, "-m", "Add `test` file."
    end

    include_examples "UnpackStrategy::detect"
    include_examples "#extract", children: ["test"]

    context "when the directory name contains an '@' symbol" do
      let(:working_copy) { mktmpdir(["", "@1.2.3"])  }

      include_examples "#extract", children: ["test"]
    end
  end

  it "exports the working copy with svn" do
    working_copy = mktmpdir
    unpack_dir = mktmpdir
    expect(SystemCommand).to receive(:run)
      .with("svn", hash_including(args: ["export", "--force", ".", unpack_dir], chdir: working_copy.to_s))
      .and_return(instance_double(SystemCommand::Result))

    described_class.new(working_copy).extract(to: unpack_dir)
  end
end
