# typed: strict
# frozen_string_literal: true

require "cmd/deps"
require "cmd/shared_examples/args_parse"

RSpec.describe Homebrew::Cmd::Deps, :integration_test, :no_api do
  include FileUtils

  before do
    setup_test_formula "bar"
    setup_test_formula "foo"
    setup_test_formula "test"
    setup_test_formula "build"
    setup_test_formula "optional"
    setup_test_formula "recommended_test"

    setup_test_formula "baz", <<~RUBY
      url "https://brew.sh/baz-1.0"
      depends_on "bar"
      depends_on "build" => :build
      depends_on "test" => :test
      depends_on "optional" => :optional
      depends_on "recommended_test" => [:recommended, :test]
      depends_on "installed"
    RUBY

    # Mock `Formula#any_version_installed?` by creating the tab in a plausible keg directory and opt link
    keg_dir = HOMEBREW_CELLAR/"installed/1.0"
    keg_dir.mkpath
    touch keg_dir/AbstractTab::FILENAME
    opt_link = HOMEBREW_PREFIX/"opt/installed"
    opt_link.parent.mkpath
    FileUtils.ln_sf keg_dir, opt_link
  end

  it "requires a formula for a dependency tree without installed packages" do
    expect { described_class.new(["--tree"]).display_dependencies([]) }.to raise_error(FormulaUnspecifiedError)
  end

  it_behaves_like "parseable arguments"

  sig { params(args: String, expected: String).void }
  def expect_dependencies(*args, expected:)
    expect { brew "deps", *args }.to be_a_success
      .and output(expected).to_stdout
      .and output(/not the actual runtime dependencies/).to_stderr
  end

  it "outputs Formula and Cask dependencies on separate lines", :aggregate_failures, :cask do
    setup_test_formula "installed"
    setup_test_formula "unar"
    expect_dependencies("baz", "--include-test", "--missing", "--skip-recommended", expected: "bar\nfoo\ntest\n")
    expect_dependencies("--cask", "--direct", "with-depends-on-everything", expected: "unar\n")
  end

  it "reads formula options without running tap code" do
    setup_test_formula "demo", <<~RUBY
      url "https://example.org/demo-1.0.tar.gz"
      depends_on "foo"
      livecheck { raise "unexpected livecheck" }
    RUBY
    expect { described_class.new(["--formula", "demo"]).run }.to output(/foo/).to_stdout
  end

  context "with --tree" do
    it "outputs all requested recursive dependencies" do
      setup_test_formula "installed", <<~RUBY
        url "https://brew.sh/installed-1.0"
        depends_on "bar"
      RUBY
      stdout = <<~EOS
        baz
        ├── bar
        │   └── foo
        ├── build
        ├── recommended_test
        └── installed
            └── bar
                └── foo

      EOS
      expect { brew "deps", "baz", "--tree", "--include-build" }
        .to be_a_success
        .and output(stdout).to_stdout
    end

    it "--prune skips already seen recursive dependencies" do
      setup_test_formula "installed", <<~RUBY
        url "https://brew.sh/installed-1.0"
        depends_on "bar"
      RUBY
      stdout = <<~EOS
        baz
        ├── bar
        │   └── foo
        ├── recommended_test
        └── installed
            └── bar (PRUNED)

      EOS
      expect { brew "deps", "baz", "--tree", "--prune" }
        .to be_a_success
        .and output(stdout).to_stdout
    end

    it "reads inputs from a Brewfile alongside named arguments" do
      setup_test_formula "installed"
      brewfile = HOMEBREW_TEMP/"deps.Brewfile"
      brewfile.write <<~BREWFILE
        brew "baz"
        tap "ignored/tap"
      BREWFILE
      stdout = <<~EOS
        bar
        └── foo

        baz
        ├── bar
        │   └── foo
        ├── recommended_test
        └── installed

      EOS
      expect { brew "deps", "--tree", "bar", "--brewfile=#{brewfile}" }
        .to be_a_success
        .and output(stdout).to_stdout
    end

    it "detects circular dependencies" do
      setup_test_formula "installed", <<~RUBY
        url "https://brew.sh/installed-1.0"
        depends_on "baz"
      RUBY
      stdout = <<~EOS
        baz
        ├── bar
        │   └── foo
        ├── recommended_test
        └── installed
            └── baz (CIRCULAR DEPENDENCY)

      EOS
      expect { brew "deps", "baz", "--tree" }
        .to be_a_failure
        .and output(stdout).to_stdout
    end
  end
end
