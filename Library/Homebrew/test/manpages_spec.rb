# typed: true
# frozen_string_literal: true

require "manpages"

RSpec.describe Homebrew::Manpages do
  before { stub_const("Cmd", Class.new(Homebrew::AbstractCommand)) }

  let(:missing_commands) do
    {
      "cmd"     => Commands.internal_commands,
      "dev-cmd" => Commands.internal_developer_commands,
    }.flat_map do |directory, commands|
      commands.reject do |command|
        spec = HOMEBREW_LIBRARY_PATH/"test/#{directory}/#{command}_spec.rb"
        spec.exist? && spec.read.match?(/:integration_test|a documented command/)
      end
    end
  end

  it "includes security team members from the README in the authors" do
    stub_const("HOMEBREW_REPOSITORY", mktmpdir)
    (HOMEBREW_REPOSITORY/"README.md").write <<~MARKDOWN
      Homebrew's [Project Leader](https://example.com/leader) is [Alice](https://github.com/alice).
      Homebrew's [Lead Maintainers](https://example.com/lead) are [Alice](https://github.com/alice).
      Homebrew's [Security Team](https://example.com/security) members are [Alice](https://github.com/alice) and [Bob](https://github.com/bob).
      Homebrew's other Maintainers are [Bob](https://github.com/bob).
    MARKDOWN
    allow(described_class).to receive_messages(
      generate_cmd_manpages:       "",
      global_cask_options_manpage: "",
      global_options_manpage:      "",
      env_vars_manpage:            "",
    )

    expect(described_class.build_man_page(quiet: true))
      .to include("Homebrew's Security Team members are Alice and Bob.")
  end

  def subcommand_parser
    Homebrew::CLI::Parser.new(Cmd) do
      usage_banner "`test` [<subcommand>]"
      description "Test command."
      switch "--global"

      subcommand "install", default: true do
        usage_banner <<~EOS
          `test install`:
          Install dependencies.
        EOS
        switch "--force"
        named_args :none
      end

      subcommand "info" do
        usage_banner <<~EOS
          `test info` <service>:
          Show service information.
        EOS
        switch "--json"
        named_args :service, min: 1
      end
    end
  end

  context "with a command with subcommands" do
    let(:sections) do
      root_section, install_and_info_sections = described_class.cmd_parser_manpage_lines(subcommand_parser)
                                                               .join
                                                               .split("`test install`:")
      install_section, info_section = install_and_info_sections.to_s.split("`test info` <service>:")
      [root_section, install_section, info_section]
    end

    it "lists global options only at the root", :aggregate_failures do
      root_section = sections.fetch(0)
      expect(root_section).to include("`--global`")
      expect(root_section).not_to include("`--force`")
      expect(root_section).not_to include("`--json`")
    end

    it "lists only install options in the install section", :aggregate_failures do
      install_section = sections.fetch(1)
      expect(install_section).to include("`--force`")
      expect(install_section).not_to include("`--json`")
    end

    it "lists only info options in the info section", :aggregate_failures do
      info_section = sections.fetch(2)
      expect(info_section).to include("`--json`")
      expect(info_section).not_to include("`--force`")
    end
  end

  context "with a command that has subcommands" do
    let(:parser) do
      Homebrew::CLI::Parser.new(Cmd) do
        usage_banner "`test` [<subcommand>]"
        description "Test command."

        subcommand "install", default: true do
          usage_banner <<~EOS
            `test install`:
            Install dependencies.
          EOS
          named_args :none
        end

        subcommand "legacy" do
          usage_banner <<~EOS
            `test legacy`:
            Delete the legacy thing.
          EOS
          named_args :none
          hide_from_man_page!
        end
      end
    end

    it "does not include subcommands hidden from the manpage", :aggregate_failures do
      manpage = described_class.cmd_parser_manpage_lines(parser).join

      expect(manpage).to include("`test install`:")
      expect(manpage).not_to include("`test legacy`:")
    end
  end

  it "does not include commands hidden from the manpage" do
    hidden_commands = %w[
      dispatch-build-bottle
      formula-analytics
      generate-analytics-api
      generate-cask-api
      generate-formula-api
      generate-internal-api
      pr-automerge
      pr-publish
      pr-pull
      pr-upload
      release
      update-license-data
      update-maintainers
      update-sponsors
    ]

    manpage = described_class.generate_cmd_manpages(
      hidden_commands.map { |command| Commands::HOMEBREW_DEV_CMD_PATH/"#{command}.rb" },
    )

    expect(manpage).not_to include(*hidden_commands)
  end

  describe "::regenerate_man_pages" do
    let(:doc_path) { mktmpdir }
    let(:man_path) { mktmpdir }

    before do
      stub_const("Homebrew::Manpages::TARGET_DOC_PATH", doc_path)
      stub_const("Homebrew::Manpages::TARGET_MAN_PATH", man_path)
      allow(described_class).to receive(:build_man_page).and_return(<<~MARKDOWN)
        brew(1) -- The Missing Package Manager
        ======================================

        ## SYNOPSIS

        `brew` <command> [undefined][link]
      MARKDOWN
    end

    it "prints the parser's warnings" do
      expect { described_class.regenerate_man_pages(quiet: true) }
        .to output(/No link definition for link ID 'link' found on line 6/).to_stderr
    end

    it "writes the man page as Markdown to the documentation and as roff to the man pages", :aggregate_failures do
      expect { described_class.regenerate_man_pages(quiet: true) }.to output.to_stderr
      expect((doc_path/"Manpage.md").read)
        .to start_with("---\n---\n# brew(1) -- The Missing Package Manager\n\n## SYNOPSIS\n\n`brew` *`command`* ")
      expect((man_path/"brew.1").read).to include(".SH \"SYNOPSIS\"\n\\fBbrew\\fP \\fIcommand\\fP ")
    end
  end

  describe "::global_cask_options_manpage" do
    it "documents each option without its value separator" do
      expect(described_class.global_cask_options_manpage)
        .to include("\n`--appdir`\n\n: Target location for Applications ")
    end
  end

  describe "::global_options_manpage" do
    it "documents each option with its short and long names" do
      expect(described_class.global_options_manpage)
        .to include("\n`-d`, `--debug`\n\n: Display any debugging information.\n")
    end
  end

  it "documents visible environment variables with their defaults" do
    stub_const("Homebrew::EnvConfig::ENVS", {
      HOMEBREW_VISIBLE:    { description: "A visible setting.", default: 3 },
      HOMEBREW_NO_DEFAULT: { description: "A setting without a default.", boolean: true },
      HOMEBREW_HIDDEN:     { description: "A hidden setting.", hidden: true },
    })

    expect(described_class.env_vars_manpage).to eq(<<~EOS)
      `HOMEBREW_VISIBLE`

      : A visible setting.


          *Default:* `3`.

      `HOMEBREW_NO_DEFAULT`

      : A setting without a default.
    EOS
  end

  context "with a command documented by comments" do
    def command_with(comments)
      path = mktmpdir/"brew-legacy.sh"
      path.write("#{comments}echo legacy\n")
      path
    end

    let(:documented_command) do
      command_with(<<~SH)
        #:  * `legacy` [<options>] <formula>
        #:
        #:  Do the legacy thing.
        #:
        #:    -f, --force                      Do it forcibly.
        #:        --dry-run                    Only print what would be done.
        #:    -d, --debug                      Display any debugging information.
      SH
    end

    it "formats the usage banner, description and options, omitting global options" do
      expect(described_class.cmd_comment_manpage_lines(documented_command)).to eq([
        "### `legacy` \\[<options>\\] <formula>\n",
        "Do the legacy thing.\n",
        "`-f`, `--force`\n\n: Do it forcibly.\n",
        "`--dry-run`\n\n: Only print what would be done.\n\n",
      ])
    end

    it "returns nothing for commands that are undocumented, hidden or only have a usage banner",
       :aggregate_failures do
      expect(described_class.cmd_comment_manpage_lines(command_with(""))).to be_nil
      expect(described_class.cmd_comment_manpage_lines(command_with("#: @hide_from_man_page\n#:  * `legacy`\n")))
        .to be_nil
      expect(described_class.cmd_comment_manpage_lines(command_with("#:  * `legacy`\n"))).to be_nil
    end

    it "includes the command in the generated man pages" do
      expect(described_class.generate_cmd_manpages([documented_command]))
        .to start_with("### `legacy` \\[<options>\\] <formula>\n\nDo the legacy thing.\n\n`-f`, `--force`\n\n")
    end
  end

  it "documents a command from its parser, converting subcommand descriptions to definition lists" do
    path = Pathname("test.rb")
    parser = Homebrew::CLI::Parser.new(Cmd) do
      usage_banner <<~EOS
        `test` [<options>] <formula>

        Test a formula.

        `test` [`list`]:
        List the tests.
      EOS
      switch "-f", "--force", description: "Force it."
      named_args :formula
    end
    allow(Homebrew::CLI::Parser).to receive(:from_cmd_path).with(path).and_return(parser)

    expect(described_class.generate_cmd_manpages([path])).to eq(<<~'EOS')
      ### `test` \[<options>\] <formula>

      Test a formula.

      `test` \[`list`\]

      : List the tests.

      `-f`, `--force`

      : Force it.

    EOS
  end

  it "has integration test coverage for every documented command" do
    expect(missing_commands).to be_empty
  end
end
