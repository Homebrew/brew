# typed: strict
# frozen_string_literal: true

require "open3"

require "cmd/--prefix"
require "cmd/shared_examples/args_parse"

RSpec.describe Homebrew::Cmd::Prefix do
  sig { params(argv: String, cache: Pathname).returns([String, T::Boolean]) }
  def formula_path_sh(*argv, cache:)
    stdout, _, status = Open3.capture3(
      {
        "HOMEBREW_CACHE"      => cache.to_s,
        "HOMEBREW_CELLAR"     => HOMEBREW_CELLAR.to_s,
        "HOMEBREW_PREFIX"     => HOMEBREW_PREFIX.to_s,
        "HOMEBREW_REPOSITORY" => HOMEBREW_REPOSITORY.to_s,
      },
      "/bin/bash", "-c", <<~SH, "bash", (HOMEBREW_LIBRARY_PATH/"formula_path.sh").to_s, *argv
        realpath() { (cd "$1" &>/dev/null && pwd -P); }
        source "$1" && shift && homebrew-formula-path "$@"
      SH
    )
    [stdout, status.success?]
  end

  it_behaves_like "parseable arguments"

  sig { params(prefix: String, name: T.nilable(String), env: T::Hash[String, String]).void }
  def expect_prefix(prefix, name = nil, env = {})
    expect { brew_sh "--prefix", *Array(name), env }
      .to output("#{prefix}\n").to_stdout
      .and not_to_output.to_stderr
      .and be_a_success
  end

  context "with a formula alias" do
    sig { returns(T::Hash[String, String]) }
    let(:env) do
      {
        "HOMEBREW_BREW_SH" => test_prefix_brew_sh,
        "HOMEBREW_CACHE"   => mktmpdir.to_s,
        "HOMEBREW_TEMP"    => HOMEBREW_TEMP.to_s,
        "https_proxy"      => "http://127.0.0.1:1",
      }
    end

    before do
      keg = (HOMEBREW_CELLAR/"testball2/1.0").tap(&:mkpath)
      %w[testball2 testball-alias].each { |name| (HOMEBREW_PREFIX/"opt"/name).make_relative_symlink(keg) }
    end

    it "prints the Homebrew prefix and resolves installed and tap aliases", :aggregate_failures, :integration_test do
      expect_prefix(ENV.fetch("HOMEBREW_PREFIX"))
      %w[testball2 testball-alias].each { |name| expect_prefix("#{HOMEBREW_PREFIX}/opt/testball2", name, env) }
      (CoreTap.instance.alias_dir/"testball-alias").make_relative_symlink(setup_test_formula("testball"))
      env["HOMEBREW_NO_INSTALL_FROM_API"] = "1"
      %w[testball testball-alias].each { |name| expect_prefix("#{HOMEBREW_PREFIX}/opt/testball", name, env) }
    end
  end

  context "when an old rack symlink points at another formula" do
    sig { returns(Pathname) }
    let(:cache) { mktmpdir }

    before do
      keg = HOMEBREW_CELLAR/"testball/0.1"
      keg.mkpath
      # `brew migrate` leaves the old name's rack behind as a symlink.
      %w[testball-old testball-renamed].each { |name| (HOMEBREW_CELLAR/name).make_relative_symlink(keg.parent) }

      (cache/"api").mkpath
      (cache/"api/formula_names.txt").write("testball\ntestball2\n")
      (cache/"api/formula_aliases.txt").write("testball-old|testball2\ntestball-renamed|testball\n")
    end

    it "leaves the old name to the Ruby command", :aggregate_failures do
      # Ruby resolves the old name to the installed rack, even though the API
      # now lists it as an alias of another formula.
      expect(Formulary.to_rack("testball-old")).to eq(HOMEBREW_CELLAR/"testball")
      expect(formula_path_sh("--prefix", "testball-old", cache:)).to eq(["", false])
      expect(formula_path_sh("--cellar", "testball-old", cache:)).to eq(["", false])
    end

    it "answers in Bash for a rack symlink that agrees with the API", :aggregate_failures do
      # A rack symlink that agrees with the API is still answered in Bash.
      expect(formula_path_sh("--prefix", "testball-renamed",
                             cache:)).to eq(["#{HOMEBREW_PREFIX}/opt/testball\n", true])
      expect(formula_path_sh("--cellar", "testball-renamed", cache:)).to eq(["#{HOMEBREW_CELLAR}/testball\n", true])
    end
  end

  context "for a Formula" do
    sig { returns(Homebrew::Cmd::Prefix) }
    let(:cmd) { described_class.new(["testball"]) }

    before do
      allow(cmd.args.named).to receive(:to_resolved_formulae)
        .and_return([instance_double(Formula, opt_prefix: HOMEBREW_PREFIX/"opt/testball")])
    end

    it "prints the prefix" do
      expect { cmd.run }
        .to output("#{HOMEBREW_PREFIX}/opt/testball\n").to_stdout
        .and not_to_output.to_stderr
    end
  end

  it "prints the Homebrew prefix without arguments" do
    expect { described_class.new([]).run }.to output("#{HOMEBREW_PREFIX}\n").to_stdout
  end

  context "with --unbrewed" do
    it "lists the files in the prefix that Homebrew did not install" do
      %w[share/unbrewed.txt share/info/dir Cellar/testball/1.0/installed.txt].each do |file|
        (HOMEBREW_PREFIX/file).dirname.mkpath
        FileUtils.touch HOMEBREW_PREFIX/file
      end

      expect { described_class.new(["--unbrewed"]).run }
        .to output(a_string_including("share/unbrewed.txt\n").and(exclude("share/info/dir", "installed.txt")))
        .to_stdout_from_any_process
    end

    it "does not take a formula argument" do
      expect { described_class.new(["--unbrewed", "testball"]).run }
        .to raise_error(UsageError, /`--unbrewed` does not take a formula argument\./)
    end
  end

  it "errors if the given Formula doesn't exist" do
    cmd = described_class.new(["nonexistent"])
    allow(cmd.args.named).to receive(:to_resolved_formulae)
      .and_raise(FormulaUnavailableError.new("nonexistent"))

    expect { cmd.run }.to raise_error(FormulaUnavailableError, /nonexistent/)
  end

  it "prints a warning when `--installed` is used and the given Formula is not installed" do
    cmd = described_class.new(["--installed", "testball"])
    allow(cmd.args.named).to receive(:to_resolved_formulae).and_return([
      instance_double(Formula, name: "testball", opt_prefix: HOMEBREW_PREFIX/"opt/testball", optlinked?: false),
    ])

    expect { cmd.run }
      .to raise_error(NotAKegError, /testball/)
  end
end
