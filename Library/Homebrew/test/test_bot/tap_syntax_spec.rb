# typed: strict
# frozen_string_literal: true

require "dev-cmd/test-bot"

RSpec.describe Homebrew::TestBot::TapSyntax do
  sig { returns(Homebrew::TestBot::TapSyntax) }
  subject(:tap_syntax) do
    described_class.new(tap: CoreTap.instance, git: "git", dry_run: true, fail_fast: false, verbose: false)
  end

  sig { params(sigil: String).void }
  def commit_formula(sigil)
    write_test_file(CoreTap.instance.path/"Formula/testball.rb", "#{sigil}\n")
    git = ["git", "-C", CoreTap.instance.path.to_s]
    Utils.safe_popen_read(*git, "init", "-b", "main")
    Utils.safe_popen_read(*git, "add", "-A")
    Utils.safe_popen_read(*git, "commit", "-m", "Add testball")
  end

  sig { returns(T::Array[String]) }
  def commands
    tap_syntax.run!(args: Homebrew::Cmd::TestBotCmd.new([]).args)
    tap_syntax.steps.map { |step| step.command.join(" ") }
  end

  describe "#run!" do
    it "type-checks an official tap that has typed files" do
      commit_formula("# typed: strict")

      expect(commands).to eq([
        "brew typecheck homebrew/core",
        "brew style homebrew/core",
        "brew readall --aliases --os=all --arch=all homebrew/core",
        "brew audit --except=installed --tap=homebrew/core",
      ])
    end

    it "does not type-check a tap without typed files" do
      commit_formula("# frozen_string_literal: true")

      expect(commands).to exclude("brew typecheck homebrew/core")
    end
  end
end
