# typed: strict
# frozen_string_literal: true

require "open3"

require "cmd/shared_examples/args_parse"
require "cmd/command"

RSpec.describe Homebrew::Cmd::Command do
  it_behaves_like "parseable arguments"

  context "when one needs it" do
    sig { returns([String, String, Process::Status]) }
    let(:command_result) do
      Open3.capture3(
        { "HOMEBREW_LIBRARY" => HOMEBREW_LIBRARY_PATH.parent.to_s },
        "/bin/bash", "-c", 'source "$1" && shift && homebrew-command-path "$@"',
        "bash", (HOMEBREW_LIBRARY_PATH/"command_path.sh").to_s, "command", "list", "ls"
      )
    end

    it "leaves the Ruby command to print every path" do
      stdout, _, status = command_result
      expect([stdout, status.success?]).to eq(["", false])
    end
  end

  it "returns the file for a given command", :integration_test do
    expect { brew "command", "info" }
      .to output(%r{#{Regexp.escape(HOMEBREW_LIBRARY_PATH.to_s)}/cmd/info.rb}o).to_stdout
      .and be_a_success
  end
end
