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

  describe "#run" do
    context "when stdout is not a TTY" do
      test_each_hash({ bash: "handler.sh", zsh: "handler.sh", fish: "handler.fish" }) do |shell, handler|
        it "prints the handler script for #{shell}" do
          allow(Utils::Shell).to receive(:parent).and_return(shell)

          expect { described_class.new([]).run }
            .to output((HOMEBREW_LIBRARY_PATH/"command-not-found"/handler).read).to_stdout
        end
      end

      it "fails for an unsupported shell" do
        allow(Utils::Shell).to receive_messages(parent: nil, preferred: :tcsh)

        expect { described_class.new([]).run }.to raise_error("Unsupported shell type tcsh")
      end
    end

    context "when stdout is a TTY" do
      before do
        allow($stdout).to receive(:tty?).and_return(true)
        allow_any_instance_of(StringIO).to receive(:tty?).and_return(true)
      end

      test_each([:bash, :zsh]) do |shell|
        it "prints how to source the handler from the #{shell} configuration" do
          allow(Utils::Shell).to receive(:parent).and_return(shell)

          expect { described_class.new([]).run }.to output(
            a_string_including("# Add the following lines to ~/.#{shell}rc\n",
                               "/Library/Homebrew/command-not-found/handler.sh\"\n"),
          ).to_stdout
        end
      end

      it "prints how to source the handler from the fish configuration" do
        allow(Utils::Shell).to receive(:parent).and_return(:fish)

        expect { described_class.new([]).run }.to output(
          a_string_including("# Add the following line to ~/.config/fish/config.fish\n",
                             "/Library/Homebrew/command-not-found/handler.fish\n"),
        ).to_stdout
      end

      it "fails for an unsupported shell" do
        allow(Utils::Shell).to receive_messages(parent: nil, preferred: :tcsh)

        expect { described_class.new([]).run }.to raise_error("Unsupported shell type tcsh")
      end
    end
  end
end
