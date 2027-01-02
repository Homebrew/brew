# typed: true
# frozen_string_literal: true

require "open3"

require "cmd/shared_examples/args_parse"
require "dev-cmd/lgtm"
require "utils/tty"

RSpec.describe Homebrew::DevCmd::Lgtm do
  it_behaves_like "parseable arguments"
  it_behaves_like "a documented command", "lgtm"

  describe "#run" do
    subject(:lgtm) { described_class.new(args) }

    let(:args) { [] }
    let(:diagnostic_checks) { instance_double(Homebrew::Diagnostic::Checks, examine_git_origin: nil) }

    before do
      allow(Utils::GemSetup).to receive(:install_bundler_gems!)
      allow(lgtm).to receive(:ohai)
      allow(lgtm).to receive(:puts)
      allow(Homebrew::Diagnostic::Checks).to receive(:new).and_return(diagnostic_checks)
      allow(Utils).to receive(:popen_read).with("git", "ls-files", "--others", "--exclude-standard", "--full-name")
                                          .and_return("")
    end

    def expect_core_checks
      expect_brew "typecheck", "homebrew/core"
      expect_brew "style", "--changed", "--fix"
    end

    def expect_brew(*args)
      expect(SystemCommand).to receive(:safe_system).with(HOMEBREW_BREW_FILE, args:).ordered
    end

    def expect_offline_checks(tap)
      expect_brew "typecheck", tap
      expect_brew "style", "--changed", "--fix"
      expect(lgtm).to receive(:opoo)
        .with("New formulae or casks were detected. Run `brew lgtm --online` to include `brew audit --new` checks.")
        .ordered
    end

    def expect_installed_formula_tests
      expect(lgtm).to receive(:opoo)
        .with("Skipping `brew test homebrew/core/newball`; the latest version is not installed.")
        .ordered
      expect_brew "test", "homebrew/core/testball"
    end

    shared_context "when run inside homebrew/core" do
      let(:tap) do
        instance_double(Tap, name: "homebrew/core", core_tap?: true, git_repository: nil)
      end

      let(:changed_formula) { instance_double(Formula, latest_version_installed?: true) }

      let(:new_formula) { instance_double(Formula, latest_version_installed?: false) }

      before do
        allow(Tap).to receive(:from_path).and_return(tap)
        allow(tap).to receive(:formula_file?) { |file| file.start_with?("Formula/") && file.end_with?(".rb") }
        allow(tap).to receive(:cask_file?).and_return(false)
        allow(Utils).to receive(:popen_read).with("git", "diff", "--name-only", "--no-relative",
                                                  "--diff-filter=AMR", "main")
                                            .and_return("Formula/testball.rb\nFormula/newball.rb\n")
        allow(Utils).to receive(:popen_read).with("git", "diff", "--name-only", "--no-relative",
                                                  "--diff-filter=AD", "main")
                                            .and_return("Formula/newball.rb\nFormula/testball.patch\n")
        allow(Formulary).to receive(:factory).with("homebrew/core/testball").and_return(changed_formula)
        allow(Formulary).to receive(:factory).with("homebrew/core/newball").and_return(new_formula)
      end
    end

    context "when run inside homebrew/core" do
      include_context "when run inside homebrew/core"

      it "audits formulae without online checks by default and skips tests for uninstalled formulae",
         :aggregate_failures do
        expect_offline_checks("homebrew/core")
        expect_brew "audit", "--strict", "--skip-style", "--formula", "homebrew/core/testball"
        expect_brew "audit", "--strict", "--skip-style", "--formula", "homebrew/core/newball"
        expect_installed_formula_tests
        lgtm.run
      end
    end

    context "when run inside homebrew/core with a non-standard git origin" do
      include_context "when run inside homebrew/core"

      before do
        allow(diagnostic_checks).to receive(:examine_git_origin)
          .and_return(Homebrew::Diagnostic::Finding.new("The current git origin is wrong."))
        allow(SystemCommand).to receive(:safe_system)
      end

      it "warns about the origin" do
        allow(lgtm).to receive(:opoo)
        expect(lgtm).to receive(:opoo).with("The current git origin is wrong.")

        lgtm.run
      end
    end

    context "when run inside homebrew/core with a configured core Git remote" do
      include_context "when run inside homebrew/core"

      before do
        ENV["HOMEBREW_CORE_GIT_REMOTE"] = "https://mirror.example/homebrew-core.git"
        allow(SystemCommand).to receive(:safe_system)
        allow(lgtm).to receive(:opoo)
      end

      it "checks the git origin against `$HOMEBREW_CORE_GIT_REMOTE`" do
        expect(diagnostic_checks).to receive(:examine_git_origin)
          .with(nil, "https://mirror.example/homebrew-core.git")

        lgtm.run
      end
    end

    context "when run inside homebrew/core with --online" do
      include_context "when run inside homebrew/core"

      let(:args) { ["--online"] }

      it "audits changed formulae with --online and new formulae with --new", :aggregate_failures do
        expect_core_checks
        expect_brew "audit", "--strict", "--online", "--skip-style", "--formula", "homebrew/core/testball"
        expect_brew "audit", "--new", "--skip-style", "--formula", "homebrew/core/newball"
        expect_installed_formula_tests
        lgtm.run
      end
    end

    context "when run inside homebrew/cask" do
      let(:tap) do
        instance_double(Tap, name: "homebrew/cask", core_tap?: false, official?: true, git_repository: nil,
default_remote: nil)
      end

      before do
        allow(Tap).to receive(:from_path).and_return(tap)
        allow(tap).to receive(:formula_file?).and_return(false)
        allow(tap).to receive(:cask_file?) { |file| file.start_with?("Casks/") }
        allow(Utils).to receive(:popen_read).with("git", "diff", "--name-only", "--no-relative",
                                                  "--diff-filter=AMR", "main")
                                            .and_return("Casks/test-cask.rb\nCasks/new-cask.rb\n")
        allow(Utils).to receive(:popen_read).with("git", "diff", "--name-only", "--no-relative",
                                                  "--diff-filter=AD", "main")
                                            .and_return("Casks/new-cask.rb\n")
      end

      it "audits casks without online checks by default", :aggregate_failures do
        expect_brew "typecheck", "homebrew/cask"
        expect_brew "style", "--changed", "--fix"
        expect(lgtm).to receive(:opoo)
          .with("New formulae or casks were detected. Run `brew lgtm --online` to include `brew audit --new` checks.")
          .ordered
        expect_brew "audit", "--strict", "--skip-style", "--cask", "homebrew/cask/test-cask"
        expect_brew "audit", "--strict", "--skip-style", "--cask", "homebrew/cask/new-cask"

        lgtm.run
      end
    end

    context "when run inside homebrew/cask with --online" do
      let(:args) { ["--online"] }
      let(:tap) do
        instance_double(Tap, name: "homebrew/cask", core_tap?: false, official?: true, git_repository: nil,
default_remote: nil)
      end

      before do
        allow(Tap).to receive(:from_path).and_return(tap)
        allow(tap).to receive(:formula_file?).and_return(false)
        allow(tap).to receive(:cask_file?) { |file| file.start_with?("Casks/") }
        allow(Utils).to receive(:popen_read).with("git", "diff", "--name-only", "--no-relative",
                                                  "--diff-filter=AMR", "main")
                                            .and_return("Casks/test-cask.jsonc\nCasks/new-cask.jsonc\n")
        allow(Utils).to receive(:popen_read).with("git", "diff", "--name-only", "--no-relative",
                                                  "--diff-filter=AD", "main")
                                            .and_return(<<~EOS)
                                              Casks/test-cask.rb
                                              Casks/test-cask.jsonc
                                              Casks/new-cask.jsonc
                                            EOS
      end

      it "audits Ruby to JSONC conversions with --online and new JSONC casks with --new", :aggregate_failures do
        expect_brew "typecheck", "homebrew/cask"
        expect_brew "style", "--changed", "--fix"
        expect_brew "audit", "--strict", "--online", "--skip-style", "--cask", "homebrew/cask/test-cask"
        expect_brew "audit", "--new", "--skip-style", "--cask", "homebrew/cask/new-cask"

        lgtm.run
      end
    end

    context "when run outside a tap" do
      before do
        allow(Tap).to receive(:from_path).and_return(nil)
        allow(diagnostic_checks).to receive(:check_brew_git_origin)
          .and_return(Homebrew::Diagnostic::Finding.new("The current git origin is wrong."))
      end

      it "warns about Homebrew's origin and runs the changed tests instead of audits", :aggregate_failures do
        expect_brew "typecheck"
        expect_brew "style", "--changed", "--fix"
        expect_brew "tests", "--changed"

        expect { lgtm.run }.to output("Warning: The current git origin is wrong.\n").to_stderr
      end
    end

    context "when run outside a tap with --online" do
      let(:args) { ["--online"] }

      before do
        allow(Tap).to receive(:from_path).and_return(nil)
        allow(diagnostic_checks).to receive(:check_brew_git_origin).and_return(nil)
      end

      it "runs the changed tests with --online", :aggregate_failures do
        expect_brew "typecheck"
        expect_brew "style", "--changed", "--fix"
        expect_brew "tests", "--changed", "--online"

        expect { lgtm.run }.not_to output.to_stderr
      end
    end

    context "when untracked formulae or casks exist" do
      let(:tap) do
        instance_double(Tap, name: "homebrew/core", core_tap?: true, git_repository: nil)
      end

      before do
        allow(Tap).to receive(:from_path).and_return(tap)
        allow(tap).to receive(:formula_file?) { |file| file.start_with?("Formula/") }
        allow(tap).to receive(:cask_file?) { |file| file.start_with?("Casks/") }
        allow(Utils).to receive(:popen_read).with("git", "diff", "--name-only", "--no-relative",
                                                  "--diff-filter=AMR", "main")
                                            .and_return("")
        allow(Utils).to receive(:popen_read).with("git", "diff", "--name-only", "--no-relative",
                                                  "--diff-filter=AD", "main")
                                            .and_return("")
        allow(Utils).to receive(:popen_read).with("git", "ls-files", "--others", "--exclude-standard", "--full-name")
                                            .and_return("Formula/newball.rb\n")
      end

      it "warns that untracked formulae and casks are skipped", :aggregate_failures do
        expect_brew "typecheck", "homebrew/core"
        expect_brew "style", "--changed", "--fix"
        expect(lgtm).to receive(:opoo)
          .with("Untracked formula or cask files are not checked by `brew lgtm`; stage or commit them first.")
          .ordered

        lgtm.run
      end
    end
  end

  describe "cache fallback" do
    subject(:help_output) do
      Bundler.with_unbundled_env do
        Open3.capture3(
          {
            "HOMEBREW_CACHE"              => read_only_cache.to_s,
            "HOMEBREW_INTEGRATION_TEST"   => "1",
            "HOMEBREW_USE_RUBY_FROM_PATH" => ENV.fetch("HOMEBREW_USE_RUBY_FROM_PATH", nil),
          },
          isolated_brew.to_s, "lgtm", "--help"
        )
      end
    end

    let(:test_root) do
      (HOMEBREW_LIBRARY_PATH.parent.parent/"tmp").mkpath
      Pathname(Dir.mktmpdir("brew-lgtm-cache-fallback-", "#{HOMEBREW_LIBRARY_PATH.parent.parent}/tmp"))
    end

    let(:read_only_cache) { test_root/"readonly-cache" }

    let(:fallback_cache) { test_root/"prefix/tmp/cache" }

    let(:cache_file) { read_only_cache/"api/cask_names.txt" }

    let(:warning) do
      %r{HOMEBREW_CACHE is not writable at .+; using .+/tmp/cache for Homebrew cache files instead\.}
    end

    def isolated_brew = test_root/"prefix/bin/brew"

    before do
      isolated_brew.dirname.mkpath
      FileUtils.cp HOMEBREW_LIBRARY_PATH.parent.parent/"bin/brew", isolated_brew
      isolated_brew.chmod(0755)
      FileUtils.ln_s HOMEBREW_LIBRARY_PATH.parent.parent/"Library", test_root/"prefix/Library"
      cache_file.dirname.mkpath
      cache_file.write("copied-from-cache\n")
      FileUtils.chmod("u-w", read_only_cache)
    end

    after do
      FileUtils.chmod("u+rwx", read_only_cache)
      FileUtils.rm_rf test_root
    end

    it "shows the help text with a read-only cache", :aggregate_failures do
      stdout, _stderr, status = help_output
      expect(status.success?).to be true
      help = Tty.strip_ansi(stdout).gsub(/\s+/, " ")
      expect(help).to include("Run brew typecheck, brew style --changed and the relevant brew tests, " \
                              "brew audit and brew test checks in one go.")
    end

    it "reports a fallback if the cache is not writable" do
      stderr = help_output.fetch(1)
      fallback = stderr.include?("HOMEBREW_CACHE is not writable")
      normal_output = be_empty.or(include("developer command"))
      expect(stderr).to(fallback ? match(warning) : normal_output)
    end

    it "preserves the copied cache contents", :aggregate_failures do
      if help_output.fetch(1).include?("HOMEBREW_CACHE is not writable")
        expect(fallback_cache/"api/cask_names.txt").to be_a_file
        expect((fallback_cache/"api/cask_names.txt").read).to eq("copied-from-cache\n")
      end
    end
  end
end
