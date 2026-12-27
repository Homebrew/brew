# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "cmd/command-not-found-init"

RSpec.describe Homebrew::Cmd::CommandNotFoundInit do
  it_behaves_like "parseable arguments"
  it_behaves_like "a documented command", "command-not-found-init"

  context "when a missing command is run with arguments" do
    before do
      bin = mktmpdir
      (bin/"brew").write "#!/bin/sh\necho \"$@\"\n"
      (bin/"brew").chmod 0755
      ENV["HOMEBREW_COMMAND_NOT_FOUND_CI"] = "1"
      ENV["PATH"] = "#{bin}:#{ENV.fetch("PATH")}"
    end

    it "looks up only the command name" do
      script = "source \"$0\"; command_not_found_handle wget --version"
      handler = HOMEBREW_LIBRARY_PATH/"command-not-found/handler.sh"
      expect(Utils.popen_read("bash", "-c", script, handler)).to eq("which-formula --explain wget\n")
    end
  end
end
