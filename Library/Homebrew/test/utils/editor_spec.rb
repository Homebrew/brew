# typed: strict
# frozen_string_literal: true

require "pty"
require "utils/editor"

RSpec.describe Utils::Editor do
  describe ".command" do
    it "uses the configured editor" do
      ENV["HOMEBREW_EDITOR"] = "vemate -w"

      expect(described_class.command).to eq("vemate -w")
    end

    it "warns when falling back to the first available editor" do
      ENV.delete("HOMEBREW_EDITOR")
      allow(Utils::Shell).to receive(:which).and_return(nil)
      allow(Utils::Shell).to receive(:which).with("subl", ORIGINAL_PATHS).and_return(Pathname("/usr/local/bin/subl"))

      expect { described_class.command }
        .to output(/Using subl because no editor was set in the environment\./).to_stderr
    end
  end

  describe ".open" do
    it "runs the editor attached to the terminal" do
      ENV["HOMEBREW_EDITOR"] = "sh -c 'test -t 0 && test -t 1'"

      PTY.open do |_control, terminal|
        $stdin.reopen(terminal)
        $stdout.reopen(terminal)

        expect { described_class.open("#{TEST_TMPDIR}/testball.rb") }.not_to raise_error
      end
    end

    it "raises when the editor fails" do
      ENV["HOMEBREW_EDITOR"] = "false"

      expect { described_class.open("#{TEST_TMPDIR}/testball.rb") }.to raise_error(ErrorDuringExecution)
    end
  end
end
