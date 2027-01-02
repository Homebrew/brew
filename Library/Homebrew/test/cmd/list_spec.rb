# typed: true
# frozen_string_literal: true

require "open3"

require "cmd/list"
require "cmd/shared_examples/args_parse"

RSpec.describe Homebrew::Cmd::List do
  let(:formulae) { %w[bar foo qux] }

  def list_versions_json(formulae: [], casks: [])
    formulae = formulae.map do |f|
      f.merge(
        linked_version:    f.fetch(:linked_version, nil),
        optlinked_version: f.fetch(:optlinked_version, nil),
        pinned_version:    f.fetch(:pinned_version, nil),
      )
    end
    casks = casks.map do |c|
      c.merge(
        pinned_version: c.fetch(:pinned_version, nil),
      )
    end
    "#{JSON.generate({ formulae:, casks: })}\n"
  end

  def install_formula_version(name, version)
    (HOMEBREW_CELLAR/name/version/"somedir").mkpath
  end

  def install_cask(token)
    cask = Cask::CaskLoader.load(token)
    InstallHelper.stub_cask_installation(cask)
    cask
  end

  def bash_list_env
    {
      "HOMEBREW_CASKROOM" => Cask::Caskroom.path.to_s,
      "HOMEBREW_CELLAR"   => HOMEBREW_CELLAR.to_s,
      "HOMEBREW_LIBRARY"  => HOMEBREW_LIBRARY_PATH.parent.to_s,
      "HOMEBREW_PREFIX"   => HOMEBREW_PREFIX.to_s,
    }
  end

  def run_list_bash(env = {})
    stdout, stderr, status = Open3.capture3(
      bash_list_env.merge(env),
      "/bin/bash", "-c", <<~SH,
        source "$1"

        stdout_file="$(mktemp)"
        stderr_file="$(mktemp)"
        trap 'rm -f "${stdout_file}" "${stderr_file}"' EXIT

        check() {
          local label="$1"
          local expected_status="$2"
          local expected_stdout="$3"
          local expected_stderr="$4"
          shift 4

          ( "$@" ) >"${stdout_file}" 2>"${stderr_file}"
          status="$?"
          if [[ "${status}" -ne "${expected_status}" ]]
          then
            echo "${label}: expected status ${expected_status}, got ${status}" >&2
            return 1
          fi
          if ! diff -u <(printf '%s' "${expected_stdout}") "${stdout_file}" >&2
          then
            echo "${label}: stdout mismatch" >&2
            return 1
          fi
          if ! diff -u <(printf '%s' "${expected_stderr}") "${stderr_file}" >&2
          then
            echo "${label}: stderr mismatch" >&2
            return 1
          fi
        }

        empty_versions_json() {
          HOMEBREW_CELLAR="${EMPTY_CELLAR}" HOMEBREW_CASKROOM="${EMPTY_CASKROOM}" \\
            homebrew-list list --versions --json
        }

        missing_jq_versions_json() {
          PATH="${NO_JQ_PATH}" HOMEBREW_PATH="${NO_JQ_PATH}" HOMEBREW_PREFIX="${NO_JQ_PREFIX}" \\
            HOMEBREW_CELLAR="${NO_JQ_CELLAR}" HOMEBREW_CASKROOM="${NO_JQ_CASKROOM}" \\
            homebrew-list list --versions --json
        }

        check "formulae and casks" 0 "${EXPECTED_PLAIN}" "${EXPECTED_PLAIN_STDERR}" homebrew-list list
        check "formula and cask versions JSON" 0 "${EXPECTED_JSON}" "" homebrew-list list --versions --json
        check "formula versions JSON" 0 "${EXPECTED_FORMULA_JSON}" "" \\
          homebrew-list list --versions --json --formula
        check "cask versions JSON" 0 "${EXPECTED_CASK_JSON}" "" homebrew-list list --versions --json --cask
        check "empty versions JSON" 0 "${EXPECTED_EMPTY_JSON}" "" empty_versions_json
        check "JSON without versions" 1 "" \\
          $'Error: `brew list --json` requires `--versions`.\\n' \\
          homebrew-list list --json
        check "JSON with ls flags" 1 "" \\
          $'Error: `brew list --versions --json` cannot be combined with `-1`, `-l`, `-r` or `-t`.\\n' \\
          homebrew-list list --versions --json -1
        check "JSON with formula and cask filters" 1 "" \\
          $'Error: `--formula` and `--cask` are mutually exclusive.\\n' \\
          homebrew-list list --versions --json --formula --cask
        check "missing jq" 1 "" $'Error: jq is required for brew list --versions --json.\\n' \\
          missing_jq_versions_json
      SH
      "bash", (HOMEBREW_LIBRARY_PATH/"list.sh").to_s
    )
    $stdout.print stdout
    $stderr.print stderr
    status
  end

  def bash_list_output(argv)
    Open3.capture3(
      bash_list_env,
      "/bin/bash", "-c", 'source "$1" && shift && homebrew-list list "$@"',
      "bash", (HOMEBREW_LIBRARY_PATH/"list.sh").to_s, *argv
    )
  end

  def ruby_list_output(argv)
    old_stdout = $stdout
    old_stderr = $stderr
    $stdout = StringIO.new
    $stderr = StringIO.new
    described_class.new(argv).run
    [$stdout.string, $stderr.string]
  ensure
    $stdout = old_stdout
    $stderr = old_stderr
  end

  it_behaves_like "parseable arguments"

  # The Bash fast path serves bare listings in production while tests usually enter
  # at the Ruby command, so drift between the two ships silently unless they are
  # tested against each other.
  context "with formulae and casks installed" do
    let(:variants) do
      [[], ["-1"], ["--formula"], ["--cask"], ["--versions", "--formula"], ["--versions", "testball"],
       ["--versions", "testball", "bar"], ["--versions", "testball", "testball"]]
    end

    before do
      install_formula_version "testball", "0.1"
      install_formula_version "bar", "1.0"
      install_cask "local-caffeine"
      FileUtils.ln_s "missing-cask", Cask::Caskroom.path/"dangling-alias"
    end

    it "matches the Bash fast path against the Ruby command", :cask do
      variants.each do |argv|
        stdout, stderr, status = bash_list_output(argv)
        expect([status.success?, stdout, stderr]).to eq([true, *ruby_list_output(argv)])
      end
    end
  end

  context "with other version listings" do
    before do
      install_formula_version "testball", "0.1"
      install_formula_version "multiple", "1.0"
      install_formula_version "multiple", "2.0"
      install_formula_version "hidden", "1.0"
    end

    it "leaves the listing to the Ruby command" do
      (HOMEBREW_CELLAR/"hidden/.hidden").mkpath

      variants = [%w[--versions --cask], %w[--versions -1], %w[--versions --formula --cask], %w[--versions ..],
                  %w[--versions testball missing], %w[--versions homebrew/core/testball], %w[--versions missing],
                  %w[--versions multiple], %w[--versions hidden], %w[--versions --formula]]

      expect(variants.select { |argv| bash_list_output(argv).last.success? }).to be_empty
    end
  end

  it "leaves an empty formula name to the Ruby command" do
    install_formula_version "testball", "0.1"

    expect(bash_list_output(["--versions", ""]).last).not_to be_success
  end

  it "leaves conflicting formula and cask filters to the Ruby command" do
    expect(bash_list_output(%w[--formula --cask]).last).not_to be_success
  end

  it "prints all installed formulae" do
    formulae.each { |f| install_formula_version f, "1.0" }

    expect { described_class.new(["--formula"]).run }
      .to output("#{formulae.join("\n")}\n").to_stdout
      .and not_to_output.to_stderr
  end

  context "for formulae installed from untrusted taps" do
    before do
      tap = Tap.fetch("thirdparty", "foo")
      write_test_file(tap.formula_dir/"untrusted.rb", <<~RUBY)
        raise "untrusted tap formula evaluated"
      RUBY
      keg = HOMEBREW_CELLAR/"untrusted/1.0"
      (keg/".brew").mkpath
      (keg/".brew/untrusted.rb").write <<~RUBY
        raise "installed untrusted formula evaluated"
      RUBY
      (keg/AbstractTab::FILENAME).write JSON.generate(source: { tap: tap.name })
    end

    after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"thirdparty" }

    it "prints full names", :trust_store do
      expect { described_class.new(["--formula", "--full-name", "-1"]).run }
        .to output("thirdparty/foo/untrusted\n").to_stdout
        .and not_to_output.to_stderr
    end
  end

  it "lists formulae before casks and sorts full names within each group", :cask do
    install_formula_version "testball", "0.1"
    casks = ["alice/tools/app", "zoo", "bar"].map { |name| instance_double(Cask::Cask, full_name: name) }
    allow(Cask::Caskroom).to receive(:casks).and_return(casks)

    expect { described_class.new(["--full-name", "-1"]).run }
      .to output("testball\nbar\nzoo\nalice/tools/app\n").to_stdout
  end

  context "with an invalid installation receipt" do
    before do
      install_formula_version "working", "1.0"
      keg = HOMEBREW_CELLAR/"broken/1.0"
      keg.mkpath
      (keg/AbstractTab::FILENAME).write "{"
    end

    it "continues listing packages" do
      expect { described_class.new(["--formula", "--full-name", "-1"]).run }
        .to output("broken\nworking\n").to_stdout
        .and output(/Could not identify the tap for broken from its installation receipt/).to_stderr
    end
  end

  describe "filtering by install-on-request status" do
    let(:on_request) do
      formula("on-request", url: "https://brew.sh/on-request-1.0")
    end
    let(:dependency) do
      formula("dependency", url: "https://brew.sh/dependency-1.0")
    end

    before do
      allow(Formula).to receive(:installed).and_return([on_request, dependency])
      allow(Tab).to receive(:for_formula).with(on_request)
                                         .and_return(instance_double(Tab, installed_on_request: true))
      allow(Tab).to receive(:for_formula).with(dependency)
                                         .and_return(instance_double(Tab, installed_on_request: false))
    end

    it "lists only formulae installed on request with --installed-on-request" do
      expect { described_class.new(["--installed-on-request"]).run }.to output("on-request\n").to_stdout
    end

    it "lists only dependencies with --no-installed-on-request" do
      expect { described_class.new(["--no-installed-on-request"]).run }.to output("dependency\n").to_stdout
    end

    it "lists every formula by category when both flags are combined" do
      expect { described_class.new(["--installed-on-request", "--no-installed-on-request"]).run }
        .to output("dependency: installed as dependency\non-request: installed on request\n").to_stdout
    end

    it "lists the most recently modified formulae first with -t" do
      [dependency, on_request].each { |formula| formula.rack.mkpath }
      an_hour_ago = Time.now - 3600
      File.utime(an_hour_ago, an_hour_ago, dependency.rack)

      expect { described_class.new(["--installed-on-request", "--no-installed-on-request", "-t"]).run }
        .to output("on-request: installed on request\ndependency: installed as dependency\n").to_stdout
    end

    it "prints full names with core formulae first with --full-name" do
      tapped = formula("another", tap: Tap.fetch("user/repo"), url: "https://brew.sh/another-1.0")
      allow(Formula).to receive(:installed).and_return([tapped, on_request])
      allow(Tab).to receive(:for_formula).with(tapped).and_return(instance_double(Tab, installed_on_request: true))

      expect { described_class.new(["--installed-on-request", "--full-name"]).run }
        .to output("on-request\nuser/repo/another\n").to_stdout
    end
  end

  it "prints the full names of named formulae" do
    tapped = formula("tapped", tap: Tap.fetch("user/repo"), url: "https://brew.sh/tapped-1.0")
    allow(Formulary).to receive(:resolve).with("tapped", any_args).and_return(tapped)

    expect { described_class.new(["--formula", "--full-name", "-1", "tapped"]).run }
      .to output("user/repo/tapped\n").to_stdout
  end

  it "lists a cask once when another Caskroom entry links to it", :cask do
    install_cask "local-caffeine"
    FileUtils.ln_s "local-caffeine", Cask::Caskroom.path/"old-caffeine"

    expect { described_class.new(["--cask", "--versions"]).run }.to output("local-caffeine 1.2.3\n").to_stdout
  end

  it "prints the files of a named cask when stdout is not a TTY", :cask do
    cask = install_cask "local-caffeine"

    expect { described_class.new(["--cask", "local-caffeine"]).run }
      .to output(a_string_including("#{cask.caskroom_path}/.metadata/")).to_stdout
  end

  context "with named packages on a TTY" do
    let(:keg) { HOMEBREW_CELLAR/"testball/0.1" }

    def touch_in_keg(*files)
      files.each do |file|
        (keg/file).dirname.mkpath
        FileUtils.touch keg/file
      end
    end

    def keg_summary
      described_class.new(["--formula", "testball"]).run
    end

    before { allow_any_instance_of(StringIO).to receive(:tty?).and_return(true) }

    it "prints every file in bin and sbin" do
      touch_in_keg "bin/testball", "sbin/helpers/testballd"

      expect { keg_summary }.to output("#{keg}/bin/testball\n#{keg}/sbin/helpers/testballd\n").to_stdout
    end

    it "prints libraries and counts the other files in lib" do
      touch_in_keg "lib/libtestball.dylib", "lib/libtestball.a", "lib/.DS_Store", "lib/pkgconfig/testball.pc"
      FileUtils.ln_s "libtestball.dylib", keg/"lib/libtestball.1.dylib"

      expect { keg_summary }.to output(<<~EOS).to_stdout
        #{keg}/lib/libtestball.dylib
        #{keg}/lib/pkgconfig/testball.pc
        #{keg}/lib/ (2 other files)
      EOS
    end

    it "prints lone files in other directories and counts several" do
      touch_in_keg "share/doc/first.txt", "share/doc/second.txt", "share/man/man1/testball.1", "share/testball.dat"

      expect { keg_summary }.to output(<<~EOS).to_stdout
        #{keg}/share/doc/ (2 files)
        #{keg}/share/man/man1/testball.1
        #{keg}/share/testball.dat
      EOS
    end

    it "prints symlinked directories with their targets" do
      touch_in_keg "libexec/include/testball.h"
      FileUtils.ln_s "libexec/include", keg/"include"

      expect { keg_summary }
        .to output("#{keg}/include -> libexec/include\n#{keg}/libexec/include/testball.h\n").to_stdout
    end

    it "only prints top-level files that are not metafiles" do
      touch_in_keg ".brew/testball.rb", "README.md", "INSTALL_RECEIPT.json", "testball.cfg"

      expect { keg_summary }.to output("#{keg}/testball.cfg\n").to_stdout
    end

    it "lists a named cask's artifacts", :cask do
      install_cask "local-caffeine"

      expect { described_class.new(["--cask", "local-caffeine"]).run }.to output(/==> App\n.*Caffeine\.app/).to_stdout
    end
  end

  context "with multiple formula versions and a cask" do
    before do
      install_formula_version "testball", "0.1"
      install_formula_version "testball", "0.2"
      install_cask "local-caffeine"

      {
        "var/homebrew/linked/testball"             => HOMEBREW_CELLAR/"testball/0.1",
        "opt/testball"                             => HOMEBREW_CELLAR/"testball/0.2",
        "var/homebrew/pinned/testball"             => HOMEBREW_CELLAR/"testball/0.2",
        "var/homebrew/pinned_casks/local-caffeine" => Cask::Caskroom.path/"local-caffeine/1.2.3",
      }.each do |link, target|
        (HOMEBREW_PREFIX/link).dirname.mkpath
        FileUtils.ln_s target, HOMEBREW_PREFIX/link
      end
      FileUtils.ln_s "missing-cask", Cask::Caskroom.path/"dangling-alias"

      %w[Cellar Caskroom prefix].each { |name| (no_jq_root/name).mkpath }

      formulae_json
    end

    let(:no_jq_root) { mktmpdir }

    let(:formulae_json) do
      [{ name: "testball", versions: ["0.1", "0.2"], linked_version: "0.1",
                         optlinked_version: "0.2", pinned_version: "0.2" }]
    end

    it "covers Bash list output and errors", :aggregate_failures, :cask, :needs_jq do
      casks_json = [{ token: "local-caffeine", versions: ["1.2.3"], pinned_version: "1.2.3" }]

      expect do
        expect(run_list_bash(
                 "EMPTY_CASKROOM"        => mktmpdir.to_s,
                 "EMPTY_CELLAR"          => mktmpdir.to_s,
                 "EXPECTED_CASK_JSON"    => list_versions_json(casks: casks_json),
                 "EXPECTED_EMPTY_JSON"   => list_versions_json,
                 "EXPECTED_FORMULA_JSON" => list_versions_json(formulae: formulae_json),
                 "EXPECTED_JSON"         => list_versions_json(formulae: formulae_json, casks: casks_json),
                 "EXPECTED_PLAIN"        => "testball\ndangling-alias\nlocal-caffeine\n",
                 "EXPECTED_PLAIN_STDERR" => "Warning: Broken Caskroom symlinks " \
                                            "(`brew cleanup` removes them): dangling-alias\n",
                 "NO_JQ_CASKROOM"        => (no_jq_root/"Caskroom").to_s,
                 "NO_JQ_CELLAR"          => (no_jq_root/"Cellar").to_s,
                 "NO_JQ_PATH"            => no_jq_root.to_s,
                 "NO_JQ_PREFIX"          => (no_jq_root/"prefix").to_s,
               )).to be_success
      end
        .to not_to_output.to_stdout.and not_to_output.to_stderr
    end
  end

  it "fails when versions JSON reaches the Ruby fallback" do
    expect { described_class.new(["--versions", "--json"]).run }
      .to raise_error(UsageError, /`brew list --versions --json` is only supported by the fast Bash path with `jq`\./)
  end

  it "fails clearly when JSON without versions reaches the Ruby fallback" do
    expect { described_class.new(["--json"]).run }
      .to raise_error(UsageError, /`brew list --json` requires `--versions`\./)
  end

  context "with a pinned formula and a dangling alias" do
    let(:cask) { Cask::CaskLoader.load("local-caffeine") }

    before do
      setup_test_formula "testball", tab_attributes: { installed_on_request: true }
      Formula["testball"].pin
      InstallHelper.stub_cask_installation(cask)
      FileUtils.ln_s "missing-cask", Cask::Caskroom.path/"dangling-alias"
    end

    after { cask.unpin }

    def expect_versions(*flags, expected:)
      expect { brew "list", *flags, "--versions" }.to output(expected).to_stdout.and be_a_success
    end

    it "prints formula and cask versions", :aggregate_failures, :cask, :integration_test do
      expect_versions(expected: "testball 0.1\nlocal-caffeine 1.2.3\n")
      cask.pin
      expect_versions("--pinned", expected: "local-caffeine 1.2.3\ntestball 0.1\n")
    end
  end

  context "when a formula receipt is invalid" do
    before do
      formula = formula("local-caffeine", url: "https://brew.sh/local-caffeine-1.0")
      allow(Formulary).to receive(:factory).with("local-caffeine").and_return(formula)
      allow(Formulary).to receive(:canonical_name).with("local-caffeine").and_return(formula.name)
      allow(formula).to receive(:possible_names).and_return([formula.name, "old-local-caffeine"])

      keg = HOMEBREW_CELLAR/"old-local-caffeine/1.0"
      keg.mkpath
      (keg/AbstractTab::FILENAME).write "{"

      cask = Cask::CaskLoader.load("local-caffeine")
      InstallHelper.stub_cask_installation(cask)
      cask.pin
    end

    it "continues listing a pinned cask", :cask do
      expect { described_class.new(["--pinned", "local-caffeine"]).list_pinned }
        .to output("local-caffeine\n").to_stdout
        .and not_to_output.to_stderr
    end
  end

  context "when an installed cask is no longer available", :cask, :no_api do
    before do
      path = CoreCaskTap.instance.cask_dir/"removed-cask.rb"
      path.dirname.mkpath
      path.write <<~RUBY
        cask "removed-cask" do
          version "1.0"
          sha256 :no_check
          url "https://example.com/removed-cask-1.0.zip"
          homepage "https://example.com/"
        end
      RUBY
      InstallHelper.stub_cask_installation(Cask::CaskLoader.load("removed-cask"))
      path.unlink
      CoreCaskTap.instance.clear_cache
    end

    test_each([[], ["removed-cask"]]) do |names|
      it "lists the installed cask version with #{names.inspect}" do
        expect { described_class.new(["--cask", "--versions", *names]).run }
          .to output("removed-cask 1.0\n").to_stdout
      end
    end
  end

  it "warns about broken Caskroom symlinks" do
    Cask::Caskroom.path.mkpath
    FileUtils.ln_s "missing-cask", Cask::Caskroom.path/"dangling-alias"

    expect { described_class.new(["--cask"]).run }
      .to output(/Broken Caskroom symlinks \(`brew cleanup` removes them\): dangling-alias/).to_stderr
  end

  it "fails for a named cask that is not installed when stdout is not a TTY", :cask do
    expect { described_class.new(["--cask", "local-caffeine"]).run }
      .to raise_error(Cask::CaskNotInstalledError, "Cask 'local-caffeine' is not installed.")
      .and not_to_output.to_stdout
  end

  context "when a named pinned package is missing" do
    let(:cask) { Cask::CaskLoader.load("local-caffeine") }

    before do
      install_formula_version "testball", "0.1"
      (HOMEBREW_PREFIX/"var/homebrew/pinned").mkpath
      FileUtils.ln_s HOMEBREW_CELLAR/"testball/0.1", HOMEBREW_PREFIX/"var/homebrew/pinned/testball"

      InstallHelper.stub_cask_installation(cask)
      cask.pin
    end

    it "lists the installed packages and reports failure", :aggregate_failures, :cask do
      expect { described_class.new(["--pinned", "--versions", "testball", "local-caffeine", "missing"]).run }
        .to output("local-caffeine 1.2.3\ntestball 0.1\n").to_stdout
      expect(Homebrew).to have_failed

      cask.unpin
    end
  end

  it "warns for explicitly named unpinned packages", :cask do
    cask = Cask::CaskLoader.load("local-caffeine")
    InstallHelper.stub_cask_installation(cask)

    expect { described_class.new(["--pinned", "--cask", "local-caffeine"]).run }
      .to not_to_output.to_stdout
      .and output(/local-caffeine not pinned/).to_stderr
  end

  it "does not fail for unpinned Caskroom entries without named arguments", :cask do
    (Cask::Caskroom.path/"broken").mkpath

    expect { described_class.new(["--pinned", "--cask"]).run }
      .to not_to_output.to_stdout
  end
end
