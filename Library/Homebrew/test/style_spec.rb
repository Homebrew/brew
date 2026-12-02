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
        formula = tap.path/"Formula/foo.rb"
        formula.dirname.mkpath
        formula.write <<~RUBY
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
    end

    it "requires test resources outside test blocks in homebrew/core without strict audits" do
      formula = dir/"Taps/homebrew/homebrew-core/Formula/foo.rb"
      formula.dirname.mkpath
      formula.write <<~RUBY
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
    let(:dir) { mktmpdir }

    it "returns true (success) for conforming file with only audit-level violations" do
      # This file is known to use non-rocket hashes and other things that trigger audit,
      # but not regular, cop violations
      target_file = HOMEBREW_LIBRARY_PATH/"utils.rb"

      style_result = described_class.check_style_and_print([target_file])

      expect(style_result).to be true
    end
  end

  describe "extensionless shell scripts" do
    let(:repository) { mktmpdir }
    let(:script) { repository/"package/scripts/postinstall" }

    before do
      stub_const("HOMEBREW_REPOSITORY", repository)
      script.dirname.mkpath
      script.write "#!/bin/bash\n"
      allow(described_class).to receive_messages(shellcheck: Pathname("shellcheck"),
                                                 shfmt_executable: Pathname("shfmt"),
                                                 run_rubocop: true, run_shellcheck: true, run_shfmt!: true)
    end

    it "includes package scripts in whole-repository shell checks" do
      expect(described_class.shell_scripts).to include(script)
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

    it "uses a tap's actionlint config when present" do
      tap_path = HOMEBREW_TAP_DIRECTORY/"homebrew/homebrew-foo"
      workflows_dir = tap_path/".github/workflows"
      workflows_dir.mkpath
      workflow = workflows_dir/"ci.yml"
      workflow.write "name: CI"

      tap_config = tap_path/".github/actionlint.yaml"
      tap_config.write "self-hosted-runner:\n  labels: []\n"

      expect(described_class).to receive(:system_command).with(
        "actionlint",
        args:         ["-shellcheck", "shellcheck",
                       "-config-file", tap_config,
                       "-ignore", "image: string; options: string",
                       "-ignore", "label .* is unknown",
                       workflow],
        env:          {},
        print_stderr: false,
        timeout:      30,
      ).and_return(actionlint_result)

      described_class.run_actionlint!([workflow])
    end

    it "falls back to HOMEBREW_REPOSITORY config when no tap config exists" do
      tap_path = HOMEBREW_TAP_DIRECTORY/"homebrew/homebrew-foo"
      workflows_dir = tap_path/".github/workflows"
      workflows_dir.mkpath
      workflow = workflows_dir/"ci.yml"
      workflow.write "name: CI"

      expect(described_class).to receive(:system_command).with(
        "actionlint",
        args:         ["-shellcheck", "shellcheck",
                       "-config-file", HOMEBREW_REPOSITORY/".github/actionlint.yaml",
                       "-ignore", "image: string; options: string",
                       "-ignore", "label .* is unknown",
                       workflow],
        env:          {},
        print_stderr: false,
        timeout:      30,
      ).and_return(actionlint_result)

      described_class.run_actionlint!([workflow])
    end

    it "falls back to HOMEBREW_REPOSITORY config when files span multiple taps" do
      tap1_path = HOMEBREW_TAP_DIRECTORY/"homebrew/homebrew-foo"
      (tap1_path/".github/workflows").mkpath
      (tap1_path/".github/actionlint.yaml").write "self-hosted-runner:\n  labels: []\n"
      workflow1 = tap1_path/".github/workflows/ci.yml"
      workflow1.write "name: CI"

      tap2_path = HOMEBREW_TAP_DIRECTORY/"homebrew/homebrew-bar"
      (tap2_path/".github/workflows").mkpath
      (tap2_path/".github/actionlint.yaml").write "self-hosted-runner:\n  labels: []\n"
      workflow2 = tap2_path/".github/workflows/ci.yml"
      workflow2.write "name: CI"

      expect(described_class).to receive(:system_command).with(
        "actionlint",
        args:         ["-shellcheck", "shellcheck",
                       "-config-file", HOMEBREW_REPOSITORY/".github/actionlint.yaml",
                       "-ignore", "image: string; options: string",
                       "-ignore", "label .* is unknown",
                       workflow1, workflow2],
        env:          {},
        print_stderr: false,
        timeout:      30,
      ).and_return(actionlint_result)

      described_class.run_actionlint!([workflow1, workflow2])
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

  describe ".run_shfmt!" do
    it "passes a matching system shfmt to the shfmt wrapper" do
      shell_file = Pathname.new("/tmp/test.sh")
      formula = instance_double(Formula)

      allow(Formula).to receive(:[]).with("shfmt").and_return(formula)
      allow(formula).to receive(:ensure_installed!).with(latest:     true,
                                                         reason:     "formatting shell scripts",
                                                         executable: "shfmt")
                                                   .and_return(Pathname.new("/usr/bin/shfmt"))

      shfmt_result = instance_double(SystemCommand::Result, success?: true, stdout: "", stderr: "")
      expect(described_class).to receive(:system_command).with(
        HOMEBREW_LIBRARY/"Homebrew/utils/shfmt.sh",
        args:         ["--language-dialect", "bash", "--indent", "2", "--case-indent", "--", shell_file],
        env:          { "HOMEBREW_SHFMT" => "/usr/bin/shfmt" },
        print_stderr: false,
        timeout:      60,
      ).and_return(shfmt_result)

      expect(described_class.run_shfmt!([shell_file])).to be true
    end

    it "accepts `then` on its own line after a multiline condition" do
      dir = mktmpdir
      # shfmt 3.15.0 and newer leave this formatting unchanged.
      fake_shfmt = dir/"shfmt"
      fake_shfmt.write "#!/bin/bash\n"
      fake_shfmt.chmod 0755
      shell_file = dir/"test.sh"
      shell_file.write <<~SH
        #!/bin/bash
        if [[ -n "${FOO}" ]] &&
           [[ -n "${BAR}" ]]
        then
          echo "foo"
        fi
      SH

      expect(described_class.run_shfmt!([shell_file], shfmt_path: fake_shfmt)).to be true
    end
  end

  describe ".run_shellcheck" do
    it "runs shellcheck in parallel chunks and merges their JSON results" do
      dir = mktmpdir
      log = dir/"shellcheck-args.log"
      fake_shellcheck = dir/"shellcheck"
      fake_shellcheck.write <<~SCRIPT
        #!/bin/bash
        echo "$*" >> "#{log}"
        echo "[]"
      SCRIPT
      fake_shellcheck.chmod 0755

      files = (1..3).map do |i|
        file = dir/"script#{i}.sh"
        file.write "#!/bin/bash\n"
        file
      end

      allow(Hardware::CPU).to receive(:cores).and_return(2)

      offenses = described_class.run_shellcheck(files, :json, shellcheck_path: fake_shellcheck)

      expect(offenses).to eq []
      chunks = log.read.lines
      expect(chunks.length).to eq 2
      first_chunk = chunks.find { |chunk| chunk.include?("script1.sh") }
      expect(first_chunk).to include("script2.sh")
      expect(first_chunk).not_to include("script3.sh")
    end

    it "raises a descriptive error when shellcheck exceeds its timeout" do
      stub_const("Homebrew::Style::SHELLCHECK_TIMEOUT", 1)
      dir = mktmpdir
      slow_shellcheck = dir/"shellcheck"
      slow_shellcheck.write "#!/bin/bash\nsleep 30\n"
      slow_shellcheck.chmod 0755
      file = dir/"script.sh"
      file.write "#!/bin/bash\n"

      expect { described_class.run_shellcheck([file], :json, shellcheck_path: slow_shellcheck) }
        .to raise_error(Timeout::Error, "shellcheck did not finish within 1s on 1 file(s).")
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

    it "passes --disable-uncorrectable when --todo is enabled" do
      result = double(status: double(exitstatus: 0), stdout: '{"files":[]}')

      expect(described_class).to receive(:system_command) do |_cmd, args:, **|
        expect(args).to include("--disable-uncorrectable")
        result
      end

      described_class.run_rubocop([ruby_file], :json, fix: true, todo: true)
    end

    it "roots RuboCop at the tap when every file is in one tap" do
      tap_path = HOMEBREW_TAP_DIRECTORY/"homebrew/homebrew-foo"
      script = tap_path/"cmd/foo.rb"
      script.dirname.mkpath
      script.write "# frozen_string_literal: true\n"
      result = double(status: double(exitstatus: 0), stdout: '{"files":[]}')

      expect(described_class).to receive(:system_command).with(
        anything,
        hash_including(args: include("--config", HOMEBREW_LIBRARY/"tap_rubocop_style.yml", script), chdir: tap_path),
      ).and_return(result)

      described_class.run_rubocop([script], :json)
    end

    it "uses the shared config when files span multiple taps" do
      scripts = %w[foo bar].map do |name|
        script = HOMEBREW_TAP_DIRECTORY/"homebrew/homebrew-#{name}/cmd/#{name}.rb"
        script.dirname.mkpath
        script.write "# frozen_string_literal: true\n"
        script
      end
      result = double(status: double(exitstatus: 0), stdout: '{"files":[]}')

      expect(described_class).to receive(:system_command).with(
        anything,
        hash_including(args: include("--config", HOMEBREW_LIBRARY/".rubocop.yml"), chdir: HOMEBREW_LIBRARY),
      ).and_return(result)

      described_class.run_rubocop(scripts, :json)
    end
  end
end
