# typed: true
# frozen_string_literal: true

require "style"

RSpec.describe Homebrew::Style do
  around do |example|
    FileUtils.ln_s HOMEBREW_LIBRARY_PATH, HOMEBREW_LIBRARY/"Homebrew"
    FileUtils.ln_s HOMEBREW_LIBRARY_PATH.parent/".rubocop.yml", HOMEBREW_LIBRARY/".rubocop.yml"

    example.run
  ensure
    FileUtils.rm_f HOMEBREW_LIBRARY/"Homebrew"
    FileUtils.rm_f HOMEBREW_LIBRARY/".rubocop.yml"
  end

  before do
    allow(Utils::GemSetup).to receive(:install_bundler_gems!)
  end

  describe ".check_style_json" do
    let(:dir) { mktmpdir }

    it "leaves third-party JSONC files alone", :aggregate_failures do
      file = write_test_file(dir/"Formula/demo.jsonc", "{}")
      expect(described_class.check_style_json([file]).for_path(file)).to be_empty
      expect(described_class.check_style_json([dir]).for_path(file)).to be_empty
    end

    it "ignores release manifests in package directories" do
      file = write_test_file(CoreTap.instance.path/"Formula/demo.json", "{}")
      expect(described_class.check_style_json([file]).for_path(file)).to be_empty
    end

    it "reports duplicate JSONC keys as style offences" do
      file = write_test_file(CoreTap.instance.path/"Formula/demo.jsonc", '{"version":"1","version":"2"}')
      expect(described_class.check_style_json([file]).for_path(file).map(&:message)).to include(/duplicate key/)
    end

    test_each([
      [CoreTap, "Formula", { install: ["go build"] }],
      [CoreCaskTap, "Casks", { artifacts: [{ app: ["Demo.app"] }] }],
    ]) do |tap, directory, fields|
      it "validates entire URLs and versions in #{directory}" do
        recipe = { version: "1", url: "https://example.org/demo", sha256: "a" * 64, **fields }
        file = tap.instance.path/directory/"demo.jsonc"
        aggregate_failures do
          [{ url: "https://?" }, { homepage: "http://example.org/a\0b" }, { version: "1.0\n../../x" }].each do |bad|
            write_test_file(file, recipe.merge(bad).to_json)
            expect(described_class.check_style_json([file]).for_path(file)).not_to be_empty
          end
          file.write(recipe.merge(url: "file:///tmp/demo", homepage: "http://example.org").to_json)
          expect(described_class.check_style_json([file]).for_path(file)).to be_empty
        end
      end
    end

    it "checks JSONC package schemas without changing comments", :aggregate_failures do
      formula = write_test_file(CoreTap.instance.path/"Formula/demo.jsonc", "{ /* keep */ }")
      cask = write_test_file(CoreCaskTap.instance.path/"Casks/demo.jsonc", '{"version":true}')
      results = described_class.check_style_json([formula, cask], fix: true)
      [formula, cask].each do |file|
        expect(results.for_path(file).map(&:cop_name)).to include("Homebrew/PackageJSON")
      end
      expect(formula.read).to eq("{ /* keep */ }")
    end

    context "with a symlinked tap checkout" do
      let(:tap) { Tap.fetch("homebrew", "checkout") }
      let(:config) { HOMEBREW_LIBRARY/"tap_rubocop_style.yml" }
      let(:script) { dir.realpath/"command.rb" }
      let(:command_cops) { %w[Homebrew/SingleUseMethod Style/TopLevelMethodDefinition] }

      before do
        tap.path.make_relative_symlink(dir)
        config.make_symlink(HOMEBREW_LIBRARY_PATH.parent/config.basename)
        script.write <<~RUBY
          def top_level_helper = 1

          class CheckoutCommand
            def run = checkout_message

            private

            def checkout_message = "hello"
          end
        RUBY
      end

      after { FileUtils.rm_f [tap.path, config] }

      it "reports a single-use method when checking a whole symlinked tap and honours tap exclusions" do
        offenses = described_class.check_style_json([tap.path], only_cops: command_cops)
        expect(offenses.for_path(script).map(&:cop_name)).to eq(["Homebrew/SingleUseMethod"])
      end

      it "counts a caller once when given both an installed path and a path through a checkout alias" do
        checkout_alias = mktmpdir/"checkout"
        checkout_alias.make_symlink(dir)
        paths = [tap.path/script.basename, checkout_alias/script.basename]
        offenses = described_class.check_style_json(paths, only_cops: command_cops)
        expect(offenses.for_path(script).map(&:cop_name)).to eq(["Homebrew/SingleUseMethod"])
      end

      it "checks the formula once when given its Ruby alias" do
        formula = write_test_file(tap.path/"Formula/foo.rb", <<~RUBY)
          class Foo < Formula
            class Worker
              def run = message

              private

              def message = "hello"
            end
          end
        RUBY
        alias_path = tap.alias_dir/"bar.rb"
        alias_path.make_relative_symlink(formula)

        offenses = described_class.check_style_json([alias_path], only_cops: ["Homebrew/SingleUseMethod"])
        expect(offenses.for_path(formula.realpath).map(&:cop_name)).to eq(["Homebrew/SingleUseMethod"])
      end

      it "finds no single tap for a file outside every tap checkout" do
        other_file = write_test_file(mktmpdir/"other.rb", "# frozen_string_literal: true\n")

        expect(described_class.single_tap_paths([other_file])).to be_nil
      end
    end

    it "requires test resources outside test blocks in homebrew/core without strict audits" do
      formula = write_test_file(dir/"Taps/homebrew/homebrew-core/Formula/foo.rb", <<~RUBY)
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tar.gz"

          test do
            resource "fixture" do
              url "https://example.com/fixture.tar.gz"
            end
            resource("fixture").stage testpath
          end
        end
      RUBY

      expect(described_class.check_style_json([formula], except_cops: ["FormulaAuditStrict"])
                            .for_path(formula)
                            .map(&:message))
        .to include('Declare test resources outside `test do` using `resource "name", :test do`.')
    end

    it "returns offenses when RuboCop reports offenses" do
      formula = dir/"my-formula.rb"

      formula.write <<~RUBY
        class MyFormula < Formula

        end
      RUBY

      style_offenses = described_class.check_style_json([formula])

      expect(style_offenses.for_path(formula.realpath).map(&:message))
        .to include("Extra empty line detected at class body beginning.")
    end
  end

  describe ".check_style_and_print" do
    it "prints the path of a JSONC cask whose token differs from its filename" do
      file = write_test_file(CoreCaskTap.instance.path/"Casks/demo.jsonc", '{"token":"other"}')
      expect { described_class.check_style_and_print([file]) }
        .to output(/demo\.jsonc: Package token must match the filename/).to_stderr
    end

    it "returns true (success) for conforming file with only audit-level violations" do
      # This file is known to use non-rocket hashes and other things that trigger audit,
      # but not regular, cop violations
      target_file = HOMEBREW_LIBRARY_PATH/"utils.rb"

      style_result = described_class.check_style_and_print([target_file])

      expect(style_result).to be true
    end

    it "annotates an offense with its line and column on GitHub Actions" do
      ENV["GITHUB_ACTIONS"] = "true"
      dir = mktmpdir
      ENV["GITHUB_WORKSPACE"] = dir.to_s
      file = write_test_file(dir/"foo.rb", "")
      offenses = [{ "path"     => file.to_s,
                    "offenses" => [{ "message" => "Trailing whitespace detected.", "corrected" => false,
                                     "location" => { "line" => 3, "column" => 7 } }] }]
      allow(described_class).to receive(:run_rubocop).with([file], :print, any_args).and_return(false)
      allow(described_class).to receive(:run_rubocop).with([file], :json, any_args).and_return(offenses)

      expect { described_class.check_style_and_print([file]) }
        .to output("::error file=foo.rb,line=3,col=7::Trailing whitespace detected.\n").to_stdout
    end

    context "when checking shell scripts and workflows" do
      let(:dir) { mktmpdir }
      let(:script) { write_test_file(dir/"script.sh", "#!/bin/bash\n") }
      let(:shellcheck_offenses) do
        [{ "path"     => script.to_s,
           "offenses" => [{ "message" => "Double quote to prevent globbing.", "cop_name" => "SC2086",
                            "severity" => "refactor", "corrected" => true,
                            "location" => { "line" => 3, "column" => 3 } }] }]
      end

      before do
        allow(described_class).to receive_messages(shellcheck: Pathname("shellcheck"), shfmt: Pathname("shfmt"),
                                                   actionlint: Pathname("actionlint"), run_rubocop: true,
                                                   run_shellcheck: true, run_shfmt!: true, run_actionlint!: true)
      end

      it "annotates each offense on GitHub Actions" do
        ENV["GITHUB_ACTIONS"] = "true"
        ENV["GITHUB_WORKSPACE"] = dir.to_s
        allow(described_class).to receive(:run_shellcheck).with([script], :print, any_args).and_return(false)
        allow(described_class).to receive(:run_shellcheck).with([script], :json, any_args)
                                                          .and_return(shellcheck_offenses)

        expect { described_class.check_style_and_print([script]) }
          .to output(/\A::error file=script\.sh,line=3,col=\d+::Double quote to prevent globbing\.\n\z/).to_stdout
      end

      it "reports whether an offense was corrected" do
        allow(described_class).to receive(:run_shellcheck).with([script], :json, any_args)
                                                          .and_return(shellcheck_offenses)

        expect(described_class.check_style_json([script]).for_path(script.realpath).map(&:corrected?)).to eq([true])
      end

      it "checks the shell scripts in a directory other than vendored ones", :aggregate_failures do
        ENV.delete("GITHUB_ACTIONS")
        write_test_file(dir/"vendor/vendored.sh", "#!/bin/bash\n")
        expect(described_class).to receive(:run_shellcheck).with([script], :print, any_args).and_return(false)

        expect(described_class.check_style_and_print([dir])).to be false
      end

      it "runs actionlint on GitHub workflows", :aggregate_failures do
        workflow = write_test_file(dir/".github/workflows/ci.yml", "name: CI\n")
        write_test_file(dir/"config.yml", "name: Config\n")
        expect(described_class).to receive(:run_actionlint!).with([workflow], any_args).and_return(false)

        expect(described_class.check_style_and_print([workflow, dir/"config.yml"])).to be false
      end

      it "skips actionlint when the actionlint workflow is checked", :aggregate_failures do
        workflow = write_test_file(dir/".github/workflows/actionlint.yml", "name: actionlint\n")
        expect(described_class).not_to receive(:run_actionlint!)

        expect(described_class.check_style_and_print([workflow])).to be true
      end
    end
  end

  describe "repository shell scripts" do
    let(:repository) { mktmpdir }
    let(:script) { repository/"package/scripts/postinstall" }

    before do
      stub_const("HOMEBREW_REPOSITORY", repository)
      script.dirname.mkpath
      script.write "#!/bin/bash\n"
      allow(described_class).to receive_messages(shellcheck: Pathname("shellcheck"),
                                                 shfmt: Pathname("shfmt"),
                                                 run_rubocop: true, run_shellcheck: true, run_shfmt!: true)
    end

    it "includes package scripts in whole-repository shell checks" do
      expect(described_class.shell_scripts).to include(script)
    end

    it "includes MDM scripts in whole-repository shell checks" do
      mdm_script = write_test_file(repository/"docs/mdm/inventory.sh", "#!/bin/bash\n")
      expect(described_class.shell_scripts).to include(mdm_script)
    end

    it "checks every shell script when the repository itself is named", :aggregate_failures do
      ENV.delete("GITHUB_ACTIONS")
      allow(described_class).to receive_messages(actionlint: Pathname("actionlint"), run_actionlint!: true)
      expect(described_class).to receive(:run_shellcheck).with(include(script), :print, any_args).and_return(false)

      expect(described_class.check_style_and_print([repository])).to be false
    end

    it "finds the repository's GitHub workflows" do
      workflow = write_test_file(repository/".github/workflows/ci.yml", "name: CI\n")
      write_test_file(repository/".github/dependabot.yml", "version: 2\n")

      expect(described_class.github_workflow_files).to eq([workflow])
    end

    test_each([:run_shellcheck, :run_shfmt!]) do |linter|
      it "reports failures from #{linter} when a package script is named explicitly" do
        ENV["GITHUB_ACTIONS"] = "true"
        allow(described_class).to receive(linter).with([script], any_args).and_return(false)
        allow(described_class).to receive(:run_shellcheck).with([script], :json, any_args).and_return([])

        expect(described_class.check_style_and_print([script])).to be false
      end
    end
  end

  describe ".run_actionlint!" do
    let(:actionlint_result) do
      instance_double(SystemCommand::Result, success?: true, stdout: "", stderr: "")
    end

    before do
      allow(described_class).to receive_messages(actionlint: "actionlint", shellcheck: "shellcheck")
      allow(Tty).to receive(:color?).and_return(false)
      allow(described_class).to receive(:system_command).and_return(actionlint_result)
    end

    context "when present" do
      let(:command_call) do
        receive(:system_command).with(
          "actionlint",
          args:         ["-shellcheck", "shellcheck",
                         "-config-file", tap_config,
                         "-ignore", "image: string; options: string",
                         "-ignore", "label .* is unknown",
                         workflow],
          print_stderr: false,
          timeout:      30,
        ).and_return(actionlint_result)
      end

      let(:workflows_dir) { tap_path/".github/workflows" }

      let(:workflow) { workflows_dir/"ci.yml" }

      let(:tap_config) { tap_path/".github/actionlint.yaml" }

      def tap_path = HOMEBREW_TAP_DIRECTORY/"homebrew/homebrew-foo"

      before do
        workflows_dir.mkpath

        workflow.write "name: CI"

        tap_config.write "self-hosted-runner:\n  labels: []\n"
      end

      it "uses a tap's actionlint config" do
        expect(described_class).to command_call

        described_class.run_actionlint!([workflow])
      end
    end

    context "when no tap config exists" do
      let(:tap_path) { HOMEBREW_TAP_DIRECTORY/"homebrew/homebrew-foo" }

      let(:workflows_dir) { tap_path/".github/workflows" }

      let(:workflow) { workflows_dir/"ci.yml" }

      before do
        workflows_dir.mkpath

        workflow.write "name: CI"
      end

      it "falls back to HOMEBREW_REPOSITORY config" do
        expect(described_class).to receive(:system_command).with(
          "actionlint",
          args:         ["-shellcheck", "shellcheck",
                         "-config-file", HOMEBREW_REPOSITORY/".github/actionlint.yaml",
                         "-ignore", "image: string; options: string",
                         "-ignore", "label .* is unknown",
                         workflow],
          print_stderr: false,
          timeout:      30,
        ).and_return(actionlint_result)

        described_class.run_actionlint!([workflow])
      end
    end

    context "when files span multiple taps" do
      let(:command_call) do
        receive(:system_command).with(
          "actionlint",
          args:         ["-shellcheck", "shellcheck",
                         "-config-file", HOMEBREW_REPOSITORY/".github/actionlint.yaml",
                         "-ignore", "image: string; options: string",
                         "-ignore", "label .* is unknown",
                         foo_workflow, bar_workflow],
          print_stderr: false,
          timeout:      30,
        ).and_return(actionlint_result)
      end

      let(:foo_workflow) { tap1_path/".github/workflows/ci.yml" }

      let(:tap2_path) { HOMEBREW_TAP_DIRECTORY/"homebrew/homebrew-bar" }

      let(:bar_workflow) { tap2_path/".github/workflows/ci.yml" }

      def tap1_path = HOMEBREW_TAP_DIRECTORY/"homebrew/homebrew-foo"

      before do
        (tap1_path/".github/workflows").mkpath
        (tap1_path/".github/actionlint.yaml").write "self-hosted-runner:\n  labels: []\n"

        foo_workflow.write "name: CI"

        (tap2_path/".github/workflows").mkpath
        (tap2_path/".github/actionlint.yaml").write "self-hosted-runner:\n  labels: []\n"

        bar_workflow.write "name: CI"
      end

      it "falls back to HOMEBREW_REPOSITORY config" do
        expect(described_class).to command_call

        described_class.run_actionlint!([foo_workflow, bar_workflow])
      end
    end
  end

  describe ".shellcheck" do
    it "uses a matching system shellcheck" do
      formula = instance_double(Formula)

      allow(Formula).to receive(:[]).with("shellcheck").and_return(formula)
      allow(formula).to receive(:ensure_installed!).with(latest:     true,
                                                         reason:     "shell style checks",
                                                         executable: "shellcheck")
                                                   .and_return(Pathname.new("/usr/bin/shellcheck"))

      expect(described_class.shellcheck).to eq(Pathname.new("/usr/bin/shellcheck"))
    end
  end

  describe ".actionlint" do
    it "uses a matching system actionlint" do
      formula = instance_double(Formula)

      allow(Formula).to receive(:[]).with("actionlint").and_return(formula)
      allow(formula).to receive(:ensure_installed!).with(latest:       true,
                                                         reason:       "GitHub Actions checks",
                                                         executable:   "actionlint",
                                                         version_args: ["-version"])
                                                   .and_return(Pathname.new("/usr/bin/actionlint"))

      expect(described_class.actionlint).to eq(Pathname.new("/usr/bin/actionlint"))
    end
  end

  describe ".shfmt" do
    it "uses a matching system shfmt" do
      formula = instance_double(Formula)
      allow(Formula).to receive(:[]).with("shfmt").and_return(formula)
      allow(formula).to receive(:ensure_installed!).with(latest:     true,
                                                         reason:     "formatting shell scripts",
                                                         executable: "shfmt")
                                                   .and_return(Pathname.new("/usr/bin/shfmt"))

      expect(described_class.shfmt).to eq(Pathname.new("/usr/bin/shfmt"))
    end
  end

  describe ".run_shfmt!" do
    test_each_hash({ false => "--diff", true => "--write" }) do |fix, flag|
      it "runs shfmt directly with #{flag}" do
        file = Pathname.new("test.sh")
        expect(described_class).to receive(:system_command).with(
          Pathname.new("/usr/bin/shfmt"),
          args:         [flag, "--language-dialect", "bash", "--indent", "2",
                         "--case-indent", "--block-next-line", "--", file],
          print_stderr: false,
          timeout:      60,
        ).and_return(instance_double(SystemCommand::Result, stdout: "", stderr: "", success?: true))

        described_class.run_shfmt!([file], fix:, shfmt_path: Pathname.new("/usr/bin/shfmt"))
      end
    end

    it "skips shfmt when all files are excluded" do
      expect(described_class).not_to receive(:system_command)

      described_class.run_shfmt!([HOMEBREW_REPOSITORY/"Dockerfile", HOMEBREW_REPOSITORY/"completions/bash/brew"],
                                 shfmt_path: Pathname.new("/usr/bin/shfmt"))
    end
  end

  describe ".run_shellcheck" do
    let(:dir) { mktmpdir }

    let(:fake_shellcheck) { dir/"shellcheck" }

    let(:files) do
      (1..3).map { |i| write_test_file(dir/"script#{i}.sh", "#!/bin/bash\n") }
    end

    let(:chunks) { log.read.lines }

    def log = dir/"shellcheck-args.log"

    before do
      fake_shellcheck.write <<~SCRIPT
        #!/bin/bash
        echo "$*" >> "#{log}"
        echo "[]"
      SCRIPT
      fake_shellcheck.chmod 0755
      allow(Hardware::CPU).to receive(:cores).and_return(2)
    end

    it "runs shellcheck in parallel chunks and merges their JSON results", :aggregate_failures do
      expect(described_class.run_shellcheck(files, :json, shellcheck_path: fake_shellcheck)).to eq([])
      expect(chunks.length).to eq 2
      first_chunk = chunks.find { |chunk| chunk.include?("script1.sh") }
      expect(first_chunk).to include("script2.sh")
      expect(first_chunk).not_to include("script3.sh")
    end

    it "converts shellcheck findings into RuboCop-style offenses" do
      script = files.fetch(0).realpath
      finding = { file: script.to_s, line: 2, endLine: 3, column: 6, endColumn: 8, level: "style", code: 2086,
                  message: "Double quote to prevent globbing.", fix: { replacements: [{ line: 2 }] } }
      fake_shellcheck.write "#!/bin/bash\ncat <<'JSON'\n#{JSON.generate([finding])}\nJSON\n"

      expect(described_class.run_shellcheck([script], :json, shellcheck_path: fake_shellcheck)).to eq(
        [{
          "path"     => script.to_s,
          "offenses" => [{
            "message"     => "Double quote to prevent globbing.",
            "cop_name"    => "SC2086",
            "severity"    => "refactor",
            "corrected"   => false,
            "correctable" => true,
            "location"    => { "start_line" => 2, "start_column" => 6, "last_line" => 3, "last_column" => 8,
                               "line" => 2, "column" => 6 },
          }],
        }],
      )
    end

    it "prints shellcheck output and reports failure when printing results", :aggregate_failures do
      fake_shellcheck.write <<~SCRIPT
        #!/bin/bash
        echo "$*" >> "#{log}"
        echo "In script1.sh line 2:"
        echo "shellcheck failed" >&2
        exit 1
      SCRIPT
      allow(Tty).to receive(:color?).and_return(true)
      out = StringIO.new
      err = StringIO.new

      expect(described_class.run_shellcheck(files.first(1), :print, shellcheck_path: fake_shellcheck, out:, err:))
        .to be false
      expect(out.string).to eq("In script1.sh line 2:\n")
      expect(err.string).to eq("shellcheck failed\n")
      expect(chunks.fetch(0)).to start_with("--format=tty ").and include(" --color=always ")
    end

    it "applies the fixes shellcheck suggests before reporting results", :aggregate_failures do
      fake_shellcheck.write <<~SCRIPT
        #!/bin/bash
        if [[ "$1" == "--format=diff" ]]; then echo "--- a/script1.sh"; else echo "[]"; fi
      SCRIPT
      patch_input = StringIO.new
      expect(Utils).to receive(:safe_popen_write).with("patch", "-g", "0", "-f", "-d", "/", "-p0")
                                                 .and_yield(patch_input)

      described_class.run_shellcheck(files.first(1), :json, fix: true, shellcheck_path: fake_shellcheck)

      expect(patch_input.string).to eq("--- a/script1.sh\n")
    end

    context "when shellcheck exceeds its timeout" do
      let(:dir) { mktmpdir }

      let(:slow_shellcheck) { dir/"shellcheck" }

      before do
        stub_const("Homebrew::Style::SHELLCHECK_TIMEOUT", 1)

        slow_shellcheck.write "#!/bin/bash\nsleep 30\n"
        slow_shellcheck.chmod 0755
      end

      it "raises a descriptive error" do
        file = dir/"script.sh"
        file.write "#!/bin/bash\n"

        expect { described_class.run_shellcheck([file], :json, shellcheck_path: slow_shellcheck) }
          .to raise_error(Timeout::Error, "shellcheck did not finish within 1s on 1 file(s).")
      end
    end
  end

  describe ".run_rubocop" do
    let(:dir) { mktmpdir }
    let(:ruby_file) { dir/"test.rb" }

    before do
      ruby_file.write <<~RUBY
        class Test
        end
      RUBY
    end

    context "when --todo is enabled" do
      let(:result) { double(status: double(exitstatus: 0), stdout: '{"files":[]}') }

      it "passes --disable-uncorrectable", :aggregate_failures do
        expect(described_class).to receive(:system_command) do |_cmd, args:, **|
          expect(args).to include("--disable-uncorrectable")
          result
        end

        described_class.run_rubocop([ruby_file], :json, fix: true, todo: true)
      end
    end

    context "when no files or the whole repository are given" do
      let(:result) { double(status: double(exitstatus: 0), stdout: '{"files":[]}') }

      test_each_hash({ "no files" => [], "the repository" => [HOMEBREW_REPOSITORY] }) do |description, paths|
        it "checks the Homebrew library when given #{description}" do
          expect(described_class).to receive(:system_command).with(
            anything,
            hash_including(args:  include(HOMEBREW_LIBRARY_PATH).and(exclude("--config")),
                           chdir: HOMEBREW_LIBRARY_PATH),
          ).and_return(result)

          described_class.run_rubocop(paths.dup, :json)
        end
      end
    end

    context "when checking the documentation" do
      let(:result) { double(status: double(exitstatus: 0), stdout: '{"files":[]}') }

      it "uses the documentation config" do
        expect(described_class).to receive(:system_command).with(
          anything,
          hash_including(args: include("--config", "#{HOMEBREW_REPOSITORY}/docs/docs_rubocop_style.yml")),
        ).and_return(result)

        described_class.run_rubocop([HOMEBREW_REPOSITORY/"docs"], :json)
      end
    end

    context "when the style cache is not writable" do
      let(:result) { double(status: double(exitstatus: 0), stdout: '{"files":[]}') }
      let(:cache_dir) { HOMEBREW_CACHE/"style" }

      before do
        cache_dir.mkpath
        cache_dir.chmod 0555
      end

      after { cache_dir.chmod 0755 }

      it "disables the RuboCop cache" do
        expect(described_class).to receive(:system_command).with(
          anything,
          hash_including(args: include("--cache", "false").and(exclude("--parallel")), env: {}),
        ).and_return(result)

        described_class.run_rubocop([ruby_file], :json)
      end
    end

    context "when only running cops from a RuboCop plugin" do
      # RuboCop's spec helpers load every plugin into this process.
      it "accepts cops from the plugins in `.rubocop.yml` before RuboCop loads them" do
        output = Utils.safe_popen_read(
          *HOMEBREW_RUBY_EXEC_ARGS, "-I", $LOAD_PATH.join(File::PATH_SEPARATOR), "-rglobal", "-rstyle", "-e", <<~RUBY
            Homebrew::Style.define_singleton_method(:system) do |*args, **|
              puts args
              exit
            end
            Homebrew::Style.run_rubocop([HOMEBREW_LIBRARY_PATH/"style.rb"], :print,
                                        only_cops: %w[InternalAffairs Performance RSpec/AggregateExamples Sorbet])
          RUBY
        )

        expect(output).to include("--only\nInternalAffairs,Performance,RSpec/AggregateExamples,Sorbet\n")
      end
    end

    context "when every file is in one tap" do
      let(:tap_path) { HOMEBREW_TAP_DIRECTORY/"homebrew/homebrew-foo" }

      let(:script) { tap_path/"cmd/foo.rb" }

      let(:result) { double(status: double(exitstatus: 0), stdout: '{"files":[]}') }

      before do
        script.dirname.mkpath
        script.write "# frozen_string_literal: true\n"
      end

      it "roots RuboCop at the tap" do
        expect(described_class).to receive(:system_command).with(
          anything,
          hash_including(args:  include("--config", "#{HOMEBREW_LIBRARY}/tap_rubocop_style.yml", script),
                         chdir: tap_path),
        ).and_return(result)

        described_class.run_rubocop([script], :json)
      end

      it "ignores excluded cops from plugins the tap configuration does not load" do
        expect(described_class).to receive(:system_command)
          .with(anything, hash_including(args: exclude("--except")))
          .and_return(result)

        described_class.run_rubocop([script], :json, except_cops: ["InternalAffairs"])
      end

      it "rejects an --only filter when the tap configuration loads none of the requested cops" do
        expect { described_class.run_rubocop([script], :json, only_cops: ["InternalAffairs"]) }
          .to raise_error(SystemExit).and output(/RuboCops InternalAffairs were not found/).to_stderr
      end
    end

    context "when files span multiple taps" do
      let(:scripts) do
        %w[foo bar].map do |name|
          script = HOMEBREW_TAP_DIRECTORY/"homebrew/homebrew-#{name}/cmd/#{name}.rb"
          script.dirname.mkpath
          script.write "# frozen_string_literal: true\n"
          script
        end
      end

      let(:result) { double(status: double(exitstatus: 0), stdout: '{"files":[]}') }

      it "uses the shared config" do
        expect(described_class).to receive(:system_command).with(
          anything,
          hash_including(args: include("--config", "#{HOMEBREW_LIBRARY}/.rubocop.yml"), chdir: HOMEBREW_LIBRARY),
        ).and_return(result)

        described_class.run_rubocop(scripts, :json)
      end
    end
  end
end
