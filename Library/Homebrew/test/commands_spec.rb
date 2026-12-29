# typed: true
# frozen_string_literal: true

require "commands"
require "trust"

# These shared contexts starting with `when` don't make sense.
RSpec.shared_context "custom internal commands" do # rubocop:disable RSpec/ContextWording
  let(:tmpdir) { mktmpdir }
  let(:cmd_path) { tmpdir/"cmd" }
  let(:dev_cmd_path) { tmpdir/"dev-cmd" }
  let(:cmds) do
    [
      # internal commands
      cmd_path/"rbcmd.rb",
      cmd_path/"shcmd.sh",

      # internal developer-commands
      dev_cmd_path/"rbdevcmd.rb",
      dev_cmd_path/"shdevcmd.sh",
    ]
  end

  before do
    stub_const("Commands::HOMEBREW_CMD_PATH", cmd_path)
    stub_const("Commands::HOMEBREW_DEV_CMD_PATH", dev_cmd_path)

    cmd_path.mkpath
    dev_cmd_path.mkpath
    cmds.each do |f|
      FileUtils.touch f
    end
  end

  after do
    FileUtils.rm_f cmds
  end
end

RSpec.describe Commands do
  include_context "custom internal commands"

  test_each(["../other", ".", ".."]) do |cmd|
    it "rejects #{cmd.inspect} before attempting to load an internal command" do
      allow(Utils::Ruby).to receive(:require?).and_raise("Loading is not permitted")

      expect(described_class.valid_internal_cmd?(cmd)).to be(false)
    end

    it "rejects #{cmd.inspect} before attempting to load an internal developer command" do
      allow(Utils::Ruby).to receive(:require?).and_raise("Loading is not permitted")

      expect(described_class.valid_internal_dev_cmd?(cmd)).to be(false)
    end
  end

  it "does not resolve a path component as an internal command path" do
    expect(described_class.path("../brew")).to be_nil
  end

  specify "::internal_commands", :aggregate_failures do
    cmds = described_class.internal_commands
    expect(cmds).to include("rbcmd"), "Ruby commands files should be recognized"
    expect(cmds).to include("shcmd"), "Shell commands files should be recognized"
    expect(cmds).not_to include("rbdevcmd"), "Dev commands shouldn't be included"
  end

  specify "::internal_commands omits commands hidden from the manpage" do
    (cmd_path/"rbcmd.rb").write("hide_from_man_page!\n")

    expect(described_class.internal_commands).not_to include("rbcmd")
  end

  specify "::internal_commands doesn't build command parsers" do
    (cmd_path/"rbcmd.rb").write("hide_from_man_page!\n")
    expect(Homebrew::CLI::Parser).not_to receive(:from_cmd_path)

    described_class.internal_commands
  end

  context "with hidden parsers" do
    let(:listed) { described_class.internal_commands + described_class.internal_developer_commands }

    let(:ruby_cmd_paths) { Commands::HOMEBREW_CMD_PATH.glob("*.rb") + Commands::HOMEBREW_DEV_CMD_PATH.glob("*.rb") }

    before do
      stub_const("Commands::HOMEBREW_CMD_PATH", HOMEBREW_LIBRARY_PATH/"cmd")
      stub_const("Commands::HOMEBREW_DEV_CMD_PATH", HOMEBREW_LIBRARY_PATH/"dev-cmd")
      listed
    end

    specify "::internal_commands and ::internal_developer_commands omit only commands" do
      mismatched = ruby_cmd_paths.select do |ruby_cmd_path|
        listed.include?(ruby_cmd_path.basename(".rb").to_s) ==
          (Homebrew::CLI::Parser.from_cmd_path(ruby_cmd_path)&.hide_from_man_page == true)
      end

      expect(mismatched).to be_empty
    end
  end

  specify "::internal_developer_commands", :aggregate_failures do
    cmds = described_class.internal_developer_commands
    expect(cmds).to include("rbdevcmd"), "Ruby commands files should be recognized"
    expect(cmds).to include("shdevcmd"), "Shell commands files should be recognized"
    expect(cmds).not_to include("rbcmd"), "Non-dev commands shouldn't be included"
  end

  describe "external command discovery" do
    let(:external_commands) { described_class.external_commands }

    before do
      dir = mktmpdir
      %w[t0.rb brew-t1 brew-t2.rb brew-t3.py].each do |file|
        path = "#{dir}/#{file}"
        FileUtils.touch path
        FileUtils.chmod 0755, path
      end

      FileUtils.touch "#{dir}/brew-t4"

      allow(described_class).to receive(:tap_cmd_directories).and_return([dir])
    end

    specify "::external_commands", :aggregate_failures do
      expect(external_commands).to include("t0"), "Executable v2 Ruby files should be included"
      expect(external_commands).to include("t1"), "Executable files should be included"
      expect(external_commands).to include("t2"), "Executable Ruby files should be included"
      expect(external_commands).to include("t3"), "Executable files with a Ruby extension should be included"
      expect(external_commands).not_to include("t4"), "Non-executable files shouldn't be included"
    end

    it "only includes commands from taps that are trusted" do
      tap_cmd_directory = HOMEBREW_TAP_DIRECTORY/"homebrew/homebrew-foo/cmd"
      tap_cmd_directory.mkpath
      tap_commands = %w[brew-trusted brew-untrusted].map { |file| tap_cmd_directory/file }
      FileUtils.touch tap_commands
      FileUtils.chmod 0755, tap_commands
      allow(described_class).to receive(:tap_cmd_directories).and_return([tap_cmd_directory])
      allow(Homebrew::Trust).to receive(:trusted_command_files).with(tap_commands).and_return(tap_commands.first(1))

      expect(external_commands).to eq(["trusted"])
    end
  end

  describe "::suggestion_message" do
    let(:internal_commands) { %w[doctor up upgrade] }
    let(:all_commands) { %w[doctor external-command up upgrade] }

    before do
      allow(described_class).to receive(:commands).with(external: false, aliases: true).and_return(internal_commands)
      allow(described_class).to receive(:commands).with(aliases: true).and_return(all_commands)
    end

    it "suggests a command for a typo" do
      expect(described_class.suggestion_message("upgrde")).to eq("\nDid you mean upgrade?")
    end

    it "suggests a command alias for a typo" do
      expect(described_class.suggestion_message("upp")).to eq("\nDid you mean up?")
    end

    it "falls back to external command suggestions" do
      expect(described_class.suggestion_message("external-comand")).to eq("\nDid you mean external-command?")
    end

    it "does not suggest a command without a close match" do
      expect(described_class.suggestion_message("zzzzzz")).to be_empty
    end
  end

  describe "::rebuild_internal_commands_completion_list" do
    describe ".internal_commands_aliases" do
      let(:repository) { mktmpdir }

      it "omits internal command aliases" do
        stub_const("HOMEBREW_REPOSITORY", repository)
        (repository/"completions").mkpath

        described_class.rebuild_internal_commands_completion_list

        commands = (repository/"completions/internal_commands_list.txt").read.lines(chomp: true)
        expect(commands & described_class.internal_commands_aliases).to be_empty
      end
    end

    context "with commands hidden from the manpage" do
      let(:repository) { mktmpdir }

      before do
        stub_const("HOMEBREW_REPOSITORY", repository)
        (repository/"completions").mkpath
        hidden_parser = instance_double(Homebrew::CLI::Parser, hide_from_man_page: true)
        allow(Homebrew::CLI::Parser).to receive(:from_cmd_path).and_call_original
        allow(Homebrew::CLI::Parser).to receive(:from_cmd_path).with(Commands::HOMEBREW_CMD_PATH/"rbcmd.rb")
                                                               .and_return(hidden_parser)
      end

      it "omits the hidden commands" do
        described_class.rebuild_internal_commands_completion_list

        commands = (repository/"completions/internal_commands_list.txt").read.lines(chomp: true)
        expect(commands).not_to include("rbcmd")
      end
    end
  end

  describe "::rebuild_commands_completion_list" do
    it "omits internal command aliases from the cached command list" do
      mktmpdir do |cache|
        stub_const("HOMEBREW_CACHE", cache)
        allow(described_class).to receive(:external_commands).and_return(["external"])

        described_class.rebuild_commands_completion_list

        commands = (cache/"all_commands_list.txt").read.lines(chomp: true)
        expect(commands & described_class.internal_commands_aliases).to be_empty
      end
    end

    it "omits commands hidden from the manpage from the cached command list" do
      mktmpdir do |cache|
        stub_const("HOMEBREW_CACHE", cache)
        allow(described_class).to receive(:external_commands).and_return(["external"])
        (cmd_path/"rbcmd.rb").write("hide_from_man_page!\n")

        described_class.rebuild_commands_completion_list

        commands = (cache/"all_commands_list.txt").read.lines(chomp: true)
        expect(commands).not_to include("rbcmd")
      end
    end

    it "does not load external command files" do
      cache = mktmpdir
      stub_const("HOMEBREW_CACHE", cache)
      allow(described_class).to receive(:external_commands).and_return(["external"])

      expect(described_class).not_to receive(:external_ruby_v2_cmd_path)

      described_class.rebuild_commands_completion_list
    end
  end

  context "with a shell command documented by comments" do
    before do
      (cmd_path/"shcmd.sh").write <<~SH
        #:  * `shcmd` [<options>] <formula>
        #:
        #:  Do the thing. Then do another thing.
        #:
        #:    -f, --force                      Do it forcibly.
        #:        --dry-run                    Only print what would be done.
        echo shcmd
      SH
    end

    it "reads the options and the description from the comments", :aggregate_failures do
      expect(described_class.command_options("shcmd"))
        .to eq([["--force", "Do it forcibly."], ["--dry-run", "Only print what would be done."]])
      expect(described_class.command_description("shcmd")).to eq("Do the thing. Then do another thing.")
      expect(described_class.command_description("shcmd", short: true)).to eq("Do the thing")
    end
  end

  it "finds no options or description for an undocumented shell command", :aggregate_failures do
    expect(described_class.command_options("shcmd")).to eq([])
    expect(described_class.command_description("shcmd")).to be_nil
  end

  specify "::command_description returns the full description from a command's parser" do
    parser = instance_double(Homebrew::CLI::Parser, description: "Do the thing. Then do another thing.")
    allow(Homebrew::CLI::Parser).to receive(:from_cmd_path).with(cmd_path/"rbcmd.rb").and_return(parser)

    expect(described_class.command_description("rbcmd")).to eq("Do the thing. Then do another thing.")
  end

  describe "::valid_ruby_cmd?" do
    before do
      stub_const("Commands::HOMEBREW_CMD_PATH", HOMEBREW_LIBRARY_PATH/"cmd")
      stub_const("Commands::HOMEBREW_DEV_CMD_PATH", HOMEBREW_LIBRARY_PATH/"dev-cmd")
    end

    it "only accepts loadable commands that are implemented in Ruby", :aggregate_failures do
      expect(described_class.valid_ruby_cmd?("--cellar")).to be(true)
      expect(described_class.valid_ruby_cmd?("formula")).to be(true)
      expect(described_class.valid_ruby_cmd?("shellenv")).to be(false)
      expect(described_class.valid_ruby_cmd?("idontexist1234")).to be(false)
    end
  end

  describe "::path" do
    specify "returns the path for an internal command", :aggregate_failures do
      expect(described_class.path("rbcmd")).to eq(Commands::HOMEBREW_CMD_PATH/"rbcmd.rb")
      expect(described_class.path("shcmd")).to eq(Commands::HOMEBREW_CMD_PATH/"shcmd.sh")
      expect(described_class.path("idontexist1234")).to be_nil
    end

    specify "returns the path for an internal developer-command" do
      expect([described_class.path("rbdevcmd"), described_class.path("shdevcmd")])
        .to eq([Commands::HOMEBREW_DEV_CMD_PATH/"rbdevcmd.rb", Commands::HOMEBREW_DEV_CMD_PATH/"shdevcmd.sh"])
    end

    specify "returns nil for a command name that escapes the command directories" do
      ENV["PATH"] = (tmpdir/"bin").tap(&:mkpath).to_s
      FileUtils.chmod "+x", cmd_path/"rbcmd.rb"

      expect(described_class.path("../../../cmd/rbcmd")).to be_nil
    end
  end
end
