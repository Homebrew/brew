# typed: true
# frozen_string_literal: true

require "completions"
require "open3"

RSpec.describe Homebrew::Completions do
  def completions_dir = HOMEBREW_REPOSITORY/"completions"
  def internal_path = HOMEBREW_REPOSITORY/"Library/Taps/homebrew/homebrew-bar"
  def external_path = HOMEBREW_REPOSITORY/"Library/Taps/foo/homebrew-bar"

  before do
    HOMEBREW_REPOSITORY.cd do
      system "git", "init"
    end
    Homebrew::Completions::SHELLS.each do |shell|
      (completions_dir/shell).mkpath
    end
    internal_path.mkpath
    allow(Tap.fetch("homebrew/bar").git_repository).to receive(:origin_url)
      .and_return("https://github.com/Homebrew/homebrew-bar")
    external_path.mkpath
  end

  after do
    FileUtils.rm_rf completions_dir
    FileUtils.rm_rf internal_path
    FileUtils.rm_rf external_path.dirname
  end

  context "when linking or unlinking completions" do
    def setup_completions(external:)
      internal_bash_completion = internal_path/"completions/bash"
      external_bash_completion = external_path/"completions/bash"

      internal_bash_completion.mkpath
      (internal_bash_completion/"foo_internal").write "#foo completions"
      if external
        external_bash_completion.mkpath
        (external_bash_completion/"foo_external").write "#foo completions"
      elsif (external_bash_completion/"foo_external").exist?
        (external_bash_completion/"foo_external").delete
      end
    end

    def setup_completions_setting(state, setting: "linkcompletions")
      HOMEBREW_REPOSITORY.cd do
        system "git", "config", "--replace-all", "homebrew.#{setting}", state.to_s
      end
    end

    def read_completions_setting(setting: "linkcompletions")
      HOMEBREW_REPOSITORY.cd do
        Utils.popen_read("git", "config", "--get", "homebrew.#{setting}").chomp.presence
      end
    end

    def delete_completions_setting(setting: "linkcompletions")
      HOMEBREW_REPOSITORY.cd do
        system "git", "config", "--unset-all", "homebrew.#{setting}"
      end
    end

    describe ".link!" do
      it "sets homebrew.linkcompletions to true", :aggregate_failures do
        setup_completions_setting false
        expect { described_class.link! }.not_to raise_error
        expect(read_completions_setting).to eq "true"
      end

      it "sets homebrew.linkcompletions to true if unset", :aggregate_failures do
        delete_completions_setting
        expect { described_class.link! }.not_to raise_error
        expect(read_completions_setting).to eq "true"
      end

      it "keeps homebrew.linkcompletions set to true", :aggregate_failures do
        setup_completions_setting true
        expect { described_class.link! }.not_to raise_error
        expect(read_completions_setting).to eq "true"
      end
    end

    describe ".unlink!" do
      it "sets homebrew.linkcompletions to false", :aggregate_failures do
        setup_completions_setting true
        expect { described_class.unlink! }.not_to raise_error
        expect(read_completions_setting).to eq "false"
      end

      it "sets homebrew.linkcompletions to false if unset", :aggregate_failures do
        delete_completions_setting
        expect { described_class.unlink! }.not_to raise_error
        expect(read_completions_setting).to eq "false"
      end

      it "keeps homebrew.linkcompletions set to false", :aggregate_failures do
        setup_completions_setting false
        expect { described_class.unlink! }.not_to raise_error
        expect(read_completions_setting).to eq "false"
      end
    end

    describe ".link_completions?" do
      it "returns true if homebrew.linkcompletions is true" do
        setup_completions_setting true
        expect(described_class.link_completions?).to be true
      end

      it "returns false if homebrew.linkcompletions is false" do
        setup_completions_setting false
        expect(described_class.link_completions?).to be false
      end

      it "returns false if homebrew.linkcompletions is not set" do
        expect(described_class.link_completions?).to be false
      end
    end

    describe ".completions_to_link?" do
      it "returns false if only internal taps have completions" do
        setup_completions external: false
        expect(described_class.completions_to_link?).to be false
      end

      it "returns true if external taps have completions" do
        setup_completions external: true
        expect(described_class.completions_to_link?).to be true
      end
    end

    describe ".show_completions_message_if_needed" do
      it "doesn't show the message if there are no completions to link" do
        setup_completions external: false
        delete_completions_setting setting: :completionsmessageshown
        expect { described_class.show_completions_message_if_needed }.not_to output.to_stdout
      end

      it "doesn't show the message if there are completions to link but the message has already been shown" do
        setup_completions external: true
        setup_completions_setting true, setting: :completionsmessageshown
        expect { described_class.show_completions_message_if_needed }.not_to output.to_stdout
      end

      it "shows the message if there are completions to link and the message hasn't already been shown" do
        setup_completions external: true
        delete_completions_setting setting: :completionsmessageshown

        message = /Homebrew completions for external commands are unlinked by default\./
        expect { described_class.show_completions_message_if_needed }
          .to output(message).to_stdout
      end
    end
  end

  context "when generating completions" do
    # TODO: re-enable this test if it can be made to take ~ 1 second or there's
    #       an actual regression.
    # describe ".update_shell_completions!" do
    #   it "generates shell completions" do
    #     klass.update_shell_completions!
    #     expect(completions_dir/"bash/brew").to be_a_file
    #   end
    # end

    let(:nested_completion_command) { "subcommand-test" }
    let(:nested_completion_subcommands) do
      [
        Homebrew::CLI::Parser::Subcommand.new(
          name:        "list",
          aliases:     ["ls"],
          description: "List test services.",
          default:     true,
        ),
        Homebrew::CLI::Parser::Subcommand.new(
          name:        "info",
          aliases:     ["i"],
          description: "Show service information.",
        ),
        Homebrew::CLI::Parser::Subcommand.new(
          name:        "start",
          aliases:     ["s"],
          description: "Start a service.",
        ),
      ]
    end

    def stub_nested_completion_command(command, subcommands)
      allow(Commands).to receive(:command_subcommands).and_call_original
      allow(Commands).to receive(:command_subcommands).with(command).and_return(subcommands)
      allow(Commands).to receive(:command_description).and_call_original
      allow(Commands).to receive(:command_description)
        .with(command, short: true)
        .and_return("Manage test services.")
      allow(Commands).to receive(:command_options).and_call_original
      allow(Commands).to receive(:command_options)
        .with(command, subcommand: nil)
        .and_return([["--global", "Use the global test file."]])
      allow(Commands).to receive(:command_options)
        .with(command, subcommand: "list")
        .and_return([["--all", "List all test services."]])
      allow(Commands).to receive(:command_options)
        .with(command, subcommand: "info")
        .and_return([["--json", "Output as JSON."]])
      allow(Commands).to receive(:command_options)
        .with(command, subcommand: "start")
        .and_return([["--file", "Use the service file from this location to `start` the service."]])
      allow(Commands).to receive(:named_args_type).and_call_original
      allow(Commands).to receive(:named_args_type)
        .with(command, subcommand: "list")
        .and_return([])
      allow(Commands).to receive(:named_args_type)
        .with(command, subcommand: "info")
        .and_return([:service])
      allow(Commands).to receive(:named_args_type)
        .with(command, subcommand: "start")
        .and_return([:service])
    end

    def stub_literal_subcommand_command(command)
      allow(Commands).to receive(:command_description).with(command, short: true).and_return("Test literals.")
      allow(Commands).to receive(:command_options).with(command, subcommand: nil)
                                                  .and_return([["--formula", ""], ["--verbose", "Be verbose."]])
      allow(Commands).to receive(:command_subcommands).with(command).and_return([])
      allow(Commands).to receive(:named_args_type).with(command).and_return([:formula, "state", "link"])
    end

    describe ".update_shell_completions!" do
      it "writes a completion file for each shell", :aggregate_failures do
        allow(Commands).to receive_messages(
          internal_commands_paths:           [HOMEBREW_LIBRARY_PATH/"cmd/missing.rb"],
          internal_developer_commands_paths: [],
        )

        expect { described_class.update_shell_completions! }
          .to output("Writing completions to #{completions_dir}\n").to_stdout
        expect((completions_dir/"bash/brew").read).to match(/^_brew_missing\(\) {$/)
        expect((completions_dir/"zsh/_brew").read).to match(/^_brew_missing\(\) {$/)
        expect((completions_dir/"fish/brew.fish").read).to match(/^__fish_brew_complete_cmd 'missing' /)
      end
    end

    describe ".format_description" do
      it "escapes single quotes" do
        expect(described_class.format_description("Homebrew's")).to eq "Homebrew'\\''s"
      end

      it "escapes single quotes for fish" do
        expect(described_class.format_description("Homebrew's", fish: true)).to eq "Homebrew\\'s"
      end

      it "removes angle brackets" do
        expect(described_class.format_description("<formula>")).to eq "formula"
      end

      it "replaces newlines with spaces" do
        expect(described_class.format_description("Homebrew\ncommand")).to eq "Homebrew command"
      end

      it "removes trailing period" do
        expect(described_class.format_description("Homebrew.")).to eq "Homebrew"
      end
    end

    describe ".command_options" do
      it "returns an array of options for a ruby command" do
        expected_options = {
          "--debug"   => "Display any debugging information.",
          "--help"    => "Show this message.",
          "--hide"    => "Act as if none of the specified <hidden> are installed. <hidden> should be " \
                         "a comma-separated list of formulae or casks.",
          "--quiet"   => "Make some output more quiet.",
          "--verbose" => "Make some output more verbose.",
        }
        expect(described_class.command_options("missing")).to eq expected_options
      end

      it "returns an array of options for a shell command" do
        expected_options = {
          "--auto-update" => "Run on auto-updates (e.g. before `brew install`). Skips some slower steps.",
          "--debug"       => "Display a trace of all shell commands as they are executed.",
          "--force"       => "Always do a slower, full update check (even if unnecessary).",
          "--help"        => "Show this message.",
          "--quiet"       => "Make some output more quiet.",
          "--verbose"     => "Print the directories checked and `git` operations performed.",
        }
        expect(described_class.command_options("update")).to eq expected_options
      end

      it "handles --[no]- options correctly" do
        options = described_class.command_options("audit")
        expect(options).not_to include("--signing", "--no-signing")
      end

      it "return an empty array if command is not found" do
        expect(described_class.command_options("foobar")).to eq({})
      end

      it "return an empty array for a command with no options" do
        expect(described_class.command_options("help")).to eq({})
      end

      it "overrides global options with local descriptions" do
        options = described_class.command_options("upgrade")
        expect(options["--verbose"]).to eq "Print the verification and post-install steps."
      end

      it "returns options for a nested subcommand", :aggregate_failures do
        stub_nested_completion_command(nested_completion_command, nested_completion_subcommands)

        root_options = described_class.command_options(nested_completion_command)
        info_options = described_class.command_options(nested_completion_command, subcommand: "info")
        start_options = described_class.command_options(nested_completion_command, subcommand: "start")

        expect(root_options).to include("--global")
        expect(root_options).not_to include("--all")
        expect(info_options).to include("--json")
        expect(info_options).not_to include("--file")
        expect(start_options).to include("--file")
        expect(start_options).not_to include("--json")
      end
    end

    describe ".command_gets_completions?" do
      it "returns true for a non-cask command with options" do
        expect(described_class.command_gets_completions?("install")).to be true
      end

      it "returns false for a non-cask command with no options" do
        expect(described_class.command_gets_completions?("help")).to be false
      end

      it "returns false for a cask command" do
        expect(described_class.command_gets_completions?("cask install")).to be false
      end
    end

    describe ".generate_bash_subcommand_completion" do
      it "returns nil if completions aren't needed" do
        expect(described_class.generate_bash_subcommand_completion("help")).to be_nil
      end

      it "returns appropriate completion for a ruby command" do
        completion = described_class.generate_bash_subcommand_completion("missing")
        expect(completion).to eq <<~COMPLETION
          _brew_missing() {
            local cur="${COMP_WORDS[COMP_CWORD]}"
            case "${cur}" in
              -*)
                __brewcomp "
                --debug
                --help
                --hide
                --quiet
                --verbose
                "
                return
                ;;
              *) ;;
            esac
            __brew_complete_formulae
            __brew_complete_casks
          }
        COMPLETION
      end

      it "returns appropriate completion for a shell command" do
        completion = described_class.generate_bash_subcommand_completion("update")
        expect(completion).to eq <<~COMPLETION
          _brew_update() {
            local cur="${COMP_WORDS[COMP_CWORD]}"
            case "${cur}" in
              -*)
                __brewcomp "
                --auto-update
                --debug
                --force
                --help
                --quiet
                --verbose
                "
                return
                ;;
              *) ;;
            esac
          }
        COMPLETION
      end

      it "returns appropriate completion for a command with multiple named arg types" do
        completion = described_class.generate_bash_subcommand_completion("upgrade")
        expect(completion).to match(/__brew_complete_installed_formulae\n  __brew_complete_installed_casks\n}$/)
      end
    end

    describe ".generate_bash_subcommand_completion with nested subcommands" do
      let(:completion) do
        stub_nested_completion_command(nested_completion_command, nested_completion_subcommands)
        described_class.generate_bash_subcommand_completion(nested_completion_command)
      end

      it "generates Bash completions", :aggregate_failures do
        expected = [
          'info|i) subcommand="info"; break ;;',
          '__brewcomp "list ls info i start s"',
          "          --global\n          \"",
          "list)\n        __brewcomp \"\n        --all",
          "__brew_complete_services",
          "        *) ;;\n      esac\n      ;;",
        ]
        expect(completion).to include(*expected)
        expect(completion).not_to include("          --all\n          \"")
      end
    end

    describe ".generate_bash_completion_file" do
      it "completes literal package names without invoking an expanding wordlist" do
        script = described_class.generate_bash_completion_file(%w[install]) + <<~'BASH'
          compgen() { return 99; }
          brew() { printf '%s\n' 'alpha' 'alpine' 'beta'; }
          COMP_WORDS=(brew install al)
          COMP_CWORD=2
          COMPREPLY=()
          __brew_complete_formulae
          printf '%s\n' "${COMPREPLY[@]}"
        BASH

        expect(Open3.capture3("/bin/bash", "-c", script).first).to eq("alpha\nalpine\n")
      end

      it "preserves literal characters and spaces in package completion records" do
        script = described_class.generate_bash_completion_file(%w[install]) + <<~'BASH'
          compgen() { return 99; }
          brew() { printf '%s\n' 'alpha*' 'alpha space' 'alpha\path' 'beta'; }
          COMP_WORDS=(brew install alpha)
          COMP_CWORD=2
          COMPREPLY=()
          __brew_complete_formulae
          printf '%s\n' "${COMPREPLY[@]}"
        BASH

        expect(Open3.capture3("/bin/bash", "-c", script).first).to eq("alpha*\nalpha space\nalpha\\path\n")
      end

      it "keeps argument completions for commands hidden from the manpage", :aggregate_failures do
        file = described_class.generate_bash_completion_file(%w[generate-internal-api])
        expect(file).to include("if [[ -n ${HOMEBREW_DEVELOPER:-} ]]")
        expect(file).to include('maintainer_cmds="generate-internal-api"')
        expect(file).to match(/^_brew_generate_internal_api\(\) {$/)
        expect(file).to match(/^ {4}generate-internal-api\) _brew_generate_internal_api ;;/)
      end
    end

    describe ".generate_bash_completion_file with install, missing and update" do
      let(:file) { described_class.generate_bash_completion_file(%w[install missing update]) }

      it "generates the Bash completion file", :aggregate_failures do
        expected = [
          /^__brewcomp\(\) {$/,
          /^__brew_complete_services\(\) {$/,
          /^_brew_install\(\) {$/,
          /^_brew_missing\(\) {$/,
          /^_brew_update\(\) {$/,
          /^_brew\(\) {$/,
          /^ {4}install\) _brew_install ;;/,
          /^ {4}missing\) _brew_missing ;;/,
          /^ {4}update\) _brew_update ;;/,
          /^complete -o bashdefault -o default -F _brew brew$/,
        ]
        expect(file).to include(*expected)
      end
    end

    describe ".generate_bash_completion_file with internal command aliases" do
      let(:file) { described_class.generate_bash_completion_file(%w[install missing up update]) }

      it "excludes the aliases from Bash command completions", :aggregate_failures do
        expected = [
          'user_aliases="$(__brew_list_aliases)"',
          'local pattern="alias: brew ([^[:space:]]+)"',
          'alias_name="${file##*/}"',
          "if read -r line && [[ ${line} =~ ${pattern} ]]; then",
          '[[ $(__brew_internal_command_alias "${line}") == "${line}" ]] || continue',
          'cmd="$(__brew_internal_command_alias "${cmd}")"',
          '__brewcomp_words "${cmds} ${maintainer_cmds} ${user_aliases}"',
          /^ {4}up\) echo "update" ;;$/,
          /^ {4}update\) _brew_update ;;$/,
        ]
        expect(file).to include(*expected)
        expect(file).not_to include("cmd_aliases", /^_brew_up\(\) {$/, /^ {4}up\) _brew_up ;;/)
      end
    end

    describe ".generate_bash_completion_file with service formulae" do
      let(:cellar) { mktmpdir/"Cellar" }

      before do
        %w[
          redis/1.0/homebrew.redis.service
          redis/2.0/sh.brew.redis.service
          memcached/1.0/homebrew.memcached.service
          postgresql@18/18.0/sh.brew.postgresql@18.service
          unbound/1.0/custom.dns.service
          no-service/1.0/bin/no-service
          nested/1.0/lib/nested.service
        ].each do |file|
          (cellar/file).dirname.mkpath
          (cellar/file).write ""
        end
      end

      it "completes unique formula names" do
        script = described_class.generate_bash_completion_file(%w[services]) + <<~'BASH'
          brew() { printf '%s\n' "$TEST_CELLAR"; }
          COMP_WORDS=(brew services start '')
          COMP_CWORD=3
          COMPREPLY=()
          __brew_complete_services
          printf '%s\n' "${COMPREPLY[@]}"
        BASH

        stdout, stderr, status = Open3.capture3({ "TEST_CELLAR" => cellar.to_s }, "/bin/bash", "-c", script)
        expect([stdout, stderr, status.exitstatus]).to eq(["memcached\npostgresql@18\nredis\nunbound\n", "", 0])
      end
    end

    describe ".generate_zsh_subcommand_completion" do
      it "returns nil if completions aren't needed" do
        expect(described_class.generate_zsh_subcommand_completion("help")).to be_nil
      end

      it "returns appropriate completion for a ruby command" do
        completion = described_class.generate_zsh_subcommand_completion("missing")
        expect(completion).to eq <<~COMPLETION
          # brew missing
          _brew_missing() {
            _arguments \\
              '--debug[Display any debugging information]' \\
              '--help[Show this message]' \\
              '--hide[Act as if none of the specified hidden are installed. hidden should be a comma-separated list of formulae or casks]' \\
              '--quiet[Make some output more quiet]' \\
              '--verbose[Make some output more verbose]' \\
              - formula \\
              '*:formula:__brew_formulae' \\
              - cask \\
              '*:cask:__brew_casks'
          }
        COMPLETION
      end

      it "returns appropriate completion for a shell command" do
        completion = described_class.generate_zsh_subcommand_completion("update")
        expect(completion).to eq <<~COMPLETION
          # brew update
          _brew_update() {
            _arguments \\
              '--auto-update[Run on auto-updates (e.g. before `brew install`). Skips some slower steps]' \\
              '--debug[Display a trace of all shell commands as they are executed]' \\
              '--force[Always do a slower, full update check (even if unnecessary)]' \\
              '--help[Show this message]' \\
              '--quiet[Make some output more quiet]' \\
              '--verbose[Print the directories checked and `git` operations performed]'
          }
        COMPLETION
      end

      it "returns appropriate completion for a command with multiple named arg types" do
        completion = described_class.generate_zsh_subcommand_completion("livecheck")
        expect(completion).to match(/'*:formula:__brew_formulae'/).and match(/'*:cask:__brew_casks'\n}$/)
      end
    end

    describe ".generate_zsh_subcommand_completion with literal subcommands" do
      it "completes the literal subcommands and an undescribed option named after an argument type" do
        stub_literal_subcommand_command("literal-test")

        expect(described_class.generate_zsh_subcommand_completion("literal-test")).to eq <<~COMPLETION
          # brew literal-test
          _brew_literal_test() {
            _arguments \\
              '--verbose[Be verbose]' \\
              - formula \\
              '--formula' \\
              '*:formula:__brew_formulae' \\
              - subcommand \\
              '*:subcommand:(state link)'
          }
        COMPLETION
      end
    end

    describe ".generate_zsh_subcommand_completion with nested subcommands" do
      let(:completion) do
        stub_nested_completion_command(nested_completion_command, nested_completion_subcommands)
        described_class.generate_zsh_subcommand_completion(nested_completion_command)
      end

      it "generates Zsh completions", :aggregate_failures do
        expected = [
          'case "$words[1]" in',
          "'1:subcommand:->subcommand'",
          "  _arguments -C \\\n    '--global[Use the global test file]' \\\n    " \
          "'1:subcommand:->subcommand'",
          "list|ls)\n        _arguments \\\n          '--all[List all test services]'",
          "'i:Show service information'",
          "info|i)",
          "*:service:__brew_services",
        ]
        expect(completion).to include(*expected)
      end

      it "lists a subcommand without a description by its names only" do
        subcommands = [Homebrew::CLI::Parser::Subcommand.new(name: "plain", aliases: ["p"])]
        stub_nested_completion_command(nested_completion_command, subcommands)

        expect(described_class.generate_zsh_subcommand_completion(nested_completion_command))
          .to include("  subcommands=(\n    'plain'\n    'p'\n  )\n")
      end
    end

    describe ".generate_zsh_subcommand_completion with internal command aliases" do
      let(:file) { described_class.generate_zsh_completion_file(%w[up update]) }

      it "omits alias functions from Zsh completions", :aggregate_failures do
        expect(file).not_to include(/^# brew up$/, /^_brew_up\(\) {$/)
        expected = [
          /^    up update$/,
          /^__brew_user_aliases\(\) {$/,
          'local pattern="alias: brew ([^[:space:]]+)"',
          'alias_name="${file:t}"',
          "if read -r line && [[ ${line} =~ ${pattern} ]]; then",
          "'user-aliases:alias:__brew_user_aliases'",
          'command="${aliases[$command_or_alias]:-$command_or_alias}"',
          'local completion_func="_brew_${command//-/_}"',
        ]
        expect(file).to include(*expected)
      end
    end

    describe ".generate_zsh_completion_file" do
      let(:expected_lines) do
        [
          "__brew_list_aliases() {",
          "__brew_services() {",
          "    up update",
          "__brew_internal_commands() {",
          "    'install:Install a formula or cask'",
          a_string_matching(/^    'missing:Check the given formula kegs and cask installations for .*'$/),
          a_string_matching(/^    'update:Update Homebrew, refresh formula and cask data .*'$/),
          "_brew_install() {",
          "_brew_missing() {",
          "_brew_update() {",
          '_brew "$@"',
        ]
      end

      it "returns the correct completion file" do
        file = described_class.generate_zsh_completion_file(%w[install missing update])
        expect(file.lines(chomp: true)).to include(*expected_lines)
      end

      it "maintainer-gates command completions but keeps argument completions for commands hidden from the manpage",
         :aggregate_failures do
        file = described_class.generate_zsh_completion_file(%w[generate-internal-api])
        expect(file).to include("if [[ -n ${HOMEBREW_DEVELOPER:-} ]]; then")
        expect(file).to match(/^      'generate-internal-api:Generate internal API data files for .*'$/)
        expect(file).to match(/^# brew generate-internal-api$/)
        expect(file).to match(/^_brew_generate_internal_api\(\) {$/)
      end
    end

    describe ".generate_fish_subcommand_completion" do
      it "returns nil if completions aren't needed" do
        expect(described_class.generate_fish_subcommand_completion("help")).to be_nil
      end

      it "returns appropriate completion for a ruby command" do
        completion = described_class.generate_fish_subcommand_completion("missing")
        expect(completion).to eq <<~COMPLETION
          __fish_brew_complete_cmd 'missing' 'Check the given formula kegs and cask installations for missing dependencies'
          __fish_brew_complete_arg 'missing' -l debug -d 'Display any debugging information'
          __fish_brew_complete_arg 'missing' -l help -d 'Show this message'
          __fish_brew_complete_arg 'missing' -l hide -d 'Act as if none of the specified hidden are installed. hidden should be a comma-separated list of formulae or casks'
          __fish_brew_complete_arg 'missing' -l quiet -d 'Make some output more quiet'
          __fish_brew_complete_arg 'missing' -l verbose -d 'Make some output more verbose'
          __fish_brew_complete_arg 'missing' -a '(__fish_brew_suggest_formulae_all)'
          __fish_brew_complete_arg 'missing' -a '(__fish_brew_suggest_casks_all)'
        COMPLETION
      end

      it "returns appropriate completion for a shell command" do
        completion = described_class.generate_fish_subcommand_completion("update")
        expect(completion).to eq <<~COMPLETION
          __fish_brew_complete_cmd 'update' 'Update Homebrew, refresh formula and cask data and run any required migrations'
          __fish_brew_complete_arg 'update' -l auto-update -d 'Run on auto-updates (e.g. before `brew install`). Skips some slower steps'
          __fish_brew_complete_arg 'update' -l debug -d 'Display a trace of all shell commands as they are executed'
          __fish_brew_complete_arg 'update' -l force -d 'Always do a slower, full update check (even if unnecessary)'
          __fish_brew_complete_arg 'update' -l help -d 'Show this message'
          __fish_brew_complete_arg 'update' -l quiet -d 'Make some output more quiet'
          __fish_brew_complete_arg 'update' -l verbose -d 'Print the directories checked and `git` operations performed'
        COMPLETION
      end

      it "returns appropriate completion for a command with multiple named arg types", :aggregate_failures do
        completion = described_class.generate_fish_subcommand_completion("upgrade")
        prefix = "__fish_brew_complete_arg 'upgrade; and not __fish_seen_argument"
        expect(completion).to match(/#{prefix} -l cask -l casks' -a '\(__fish_brew_suggest_formulae_installed\)'/)
        expect(completion).to match(/#{prefix} -l formula -l formulae' -a '\(__fish_brew_suggest_casks_installed\)'/)
      end
    end

    describe ".generate_fish_subcommand_completion with an internal command alias" do
      it "only completes the arguments", :aggregate_failures do
        completion = described_class.generate_fish_subcommand_completion("up")

        expect(completion).to start_with("__fish_brew_complete_arg 'up' -l auto-update ")
        expect(completion).not_to include("__fish_brew_complete_cmd")
      end

      it "only completes the subcommands and arguments of a command with nested subcommands" do
        stub_nested_completion_command("up", nested_completion_subcommands)

        expect(described_class.generate_fish_subcommand_completion("up"))
          .to start_with("__fish_brew_complete_sub_cmd 'up' 'list' 'List test services'\n")
      end
    end

    describe ".generate_fish_subcommand_completion with literal subcommands" do
      it "completes the literal subcommands before the options and typed arguments" do
        stub_literal_subcommand_command("literal-test")

        expect(described_class.generate_fish_subcommand_completion("literal-test")).to eq <<~COMPLETION
          __fish_brew_complete_cmd 'literal-test' 'Test literals'
          __fish_brew_complete_sub_cmd 'literal-test' 'state'
          __fish_brew_complete_sub_cmd 'literal-test' 'link'
          __fish_brew_complete_arg 'literal-test' -l formula
          __fish_brew_complete_arg 'literal-test' -l verbose -d 'Be verbose'
          __fish_brew_complete_arg 'literal-test' -a '(__fish_brew_suggest_formulae_all)'
        COMPLETION
      end
    end

    describe ".generate_fish_named_args" do
      it "completes literal subcommands before typed arguments" do
        stub_literal_subcommand_command("literal-test")

        expect(described_class.generate_fish_named_args("literal-test", [:formula, "state", "link"])).to eq([
          "__fish_brew_complete_sub_cmd 'literal-test' 'state'",
          "__fish_brew_complete_sub_cmd 'literal-test' 'link'",
          "__fish_brew_complete_arg 'literal-test' -a '(__fish_brew_suggest_formulae_all)'",
        ])
      end

      it "stops completing a package type once the other type's option is given" do
        prefix = "__fish_brew_complete_arg 'upgrade; and not __fish_seen_argument"

        expect(described_class.generate_fish_named_args("upgrade", [:installed_formula, :installed_cask])).to eq([
          "#{prefix} -l cask -l casks' -a '(__fish_brew_suggest_formulae_installed)'",
          "#{prefix} -l formula -l formulae' -a '(__fish_brew_suggest_casks_installed)'",
        ])
      end
    end

    describe ".generate_fish_subcommand_completion with nested subcommands" do
      before { stub_nested_completion_command(nested_completion_command, nested_completion_subcommands) }

      let(:root_option) { "__fish_brew_complete_arg 'subcommand-test; and [ (count (__fish_brew_args)) = 1 ]' " }

      let(:expected_lines) do
        [
          "__fish_brew_complete_sub_cmd 'subcommand-test' 'info'",
          "__fish_brew_complete_sub_cmd 'subcommand-test' 'i' " \
          "'Show service information'",
          "#{root_option}-l global -d 'Use the global test file'",
          "__fish_brew_complete_sub_arg 'subcommand-test' 'list ls' " \
          "-l all -d 'List all test services'",
          "__fish_brew_complete_sub_arg 'subcommand-test' 'info i' " \
          "-a '(__fish_brew_suggest_services)'",
        ]
      end

      it "completes aliases and scoped arguments", :aggregate_failures do
        completion = described_class.generate_fish_subcommand_completion(nested_completion_command)
        expect(completion).to include(*expected_lines)
      end
    end

    describe ".generate_fish_subcommand_completion with commands hidden from the manpage" do
      let(:completion) { described_class.generate_fish_subcommand_completion("generate-internal-api") }

      it "restricts command completions to maintainers and keeps argument completions" do
        expect(completion).to include(
          "set -q HOMEBREW_DEVELOPER",
          "-a 'generate-internal-api'",
          "__fish_brew_complete_arg 'generate-internal-api' -l dry-run",
        )
      end
    end

    describe ".generate_fish_completion_file" do
      it "returns the correct completion file", :aggregate_failures do
        file = described_class.generate_fish_completion_file(%w[install missing update])
        expect(file).to match(/^function __fish_brew_complete_cmd/)
        expect(file).to match(/^__fish_brew_complete_cmd 'install' 'Install a formula or cask'$/)
        expect(file).to match(/^__fish_brew_complete_cmd 'missing' 'Check the given formula kegs and cask .*'$/)
        expect(file).to match(/^__fish_brew_complete_cmd 'update' 'Update Homebrew, refresh formula .*'$/)
      end
    end

    describe ".generate_fish_completion_file with internal command aliases" do
      let(:file) { described_class.generate_fish_completion_file(%w[up update]) }

      it "omits aliases from Fish command completions", :aggregate_failures do
        expect(file).not_to include(/^__fish_brew_complete_cmd 'up'/, /^__fish_brew_complete_arg 'up'/)
        expected = [
          /^function __fish_brew_suggest_aliases/,
          "set -l alias_name (string replace -r '^.*/' '' -- $file)",
          "set -l match (string match -rg 'alias: brew ([^[:space:]]+)' -- $line)",
          "    __fish_brew_suggest_aliases\nend",
          /^        case 'up'$/,
          /^            echo 'update'$/,
          "set -l cmd (__fish_brew_expand_alias $args[1])",
          /^__fish_brew_complete_cmd 'update'/,
        ]
        expect(file).to include(*expected)
      end
    end
  end
end
