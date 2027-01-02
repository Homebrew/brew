# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/generate-man-completions"

RSpec.describe Homebrew::DevCmd::GenerateManCompletions do
  it_behaves_like "parseable arguments"
  it_behaves_like "a documented command", "generate-man-completions"

  context "without an error" do
    sig { returns(Homebrew::DevCmd::GenerateManCompletions) }
    let!(:command) { described_class.new([]) }

    before do
      allow(Utils::GemSetup).to receive(:install_bundler_gems!)
      allow(Commands).to receive(:rebuild_internal_commands_completion_list)
      allow(Homebrew::Manpages).to receive(:regenerate_man_pages)
      allow(Homebrew::Completions).to receive(:update_shell_completions!)
      allow(command).to receive(:system_command)
        .and_return(instance_double(SystemCommand::Result, status: instance_double(Process::Status, success?: true)))
    end

    it "reports an unchanged manpage and completions" do
      expect { command.run }
        .to output("No changes to manpage or completions.\n").to_stdout
        .and not_to_output.to_stderr.and change(Homebrew, :failed?).to(true)
    end
  end

  context "with a diff" do
    sig { returns(Homebrew::DevCmd::GenerateManCompletions) }
    let!(:command) { described_class.new([]) }

    before do
      allow(Utils::GemSetup).to receive(:install_bundler_gems!)
      allow(Commands).to receive(:rebuild_internal_commands_completion_list)
      allow(Homebrew::Manpages).to receive(:regenerate_man_pages)
      allow(Homebrew::Completions).to receive(:update_shell_completions!)
    end

    sig { params(diff: String).void }
    def stub_diff(diff)
      allow(command).to receive(:system_command).and_return(
        instance_double(SystemCommand::Result, stdout: diff,
                                               status: instance_double(Process::Status, success?: false)),
      )
    end

    it "reports a manpage that only changed its date" do
      stub_diff(<<~DIFF)
         1 file changed, 1 insertion(+), 1 deletion(-)

        --- a/manpages/brew.1
        +++ b/manpages/brew.1
        -.TH "BREW" "1" "November 2026" "Homebrew"
        +.TH "BREW" "1" "December 2026" "Homebrew"
      DIFF

      expect { command.run }
        .to output("No changes to manpage or completions other than the date.\n").to_stdout
        .and change(Homebrew, :failed?).to(true)
    end

    it "reports an updated manpage and completions", :aggregate_failures do
      stub_diff(" 2 files changed, 3 insertions(+), 1 deletion(-)\n")

      expect { command.run }.to output("Manpage and completions updated.\n").to_stdout
      expect(Homebrew).not_to have_failed
    end
  end
end
