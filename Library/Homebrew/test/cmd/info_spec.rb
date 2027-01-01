# typed: true
# frozen_string_literal: true

require "cmd/info"
require "cmd/shared_examples/args_parse"
require "cask/info"

RSpec.describe Homebrew::Cmd::Info do
  before do
    allow(DevelopmentTools).to receive_messages(needs_libc_formula?: false, needs_compiler_formula?: false)
  end

  after { FileUtils.rm_rf [HOMEBREW_TAP_DIRECTORY/"ataraxy-labs", HOMEBREW_TAP_DIRECTORY/"stripe"] }

  RSpec::Matchers.define :a_json_string do |expected = nil|
    match do |actual|
      parsed = JSON.parse(actual)
      expected.nil? || values_match?(expected, parsed)
    rescue JSON::ParserError
      false
    end
  end

  it "reads formula metadata without running tap code", :no_api do
    write_test_file(CoreTap.instance.new_formula_path("demo"), <<~RUBY)
      class Demo < Formula
        url "https://example.org/demo-2.0.tar.gz"
        desc "Static metadata"
        livecheck { raise "unexpected livecheck" }
        def caveats = raise "unexpected caveats"
        service { raise "unexpected service" }
        def install = raise "unexpected install"
        test { raise "unexpected test" }
      end
    RUBY
    expected = include("desc" => "Static metadata", "unavailable_fields" => include("caveats", "service"))
    expect { described_class.new(["--formula", "--json=v2", "demo"]).run }
      .to output(a_json_string(include("formulae" => [expected]))).to_stdout
  end

  it "reads cask metadata without running tap code", :no_api do
    write_test_file(CoreCaskTap.instance.cask_dir/"d/demo.rb", <<~'RUBY')
      cask "demo" do
        version "2.0"
        sha256 :no_check
        url "https://example.org/demo-#{version}.zip"
        name "Demo"
        app "Demo.app"
        caveats { raise "unexpected caveats" }
        livecheck { strategy :extract_plist }
      end
    RUBY
    expected = include("url" => end_with("demo-2.0.zip"), "autobump" => nil,
                       "unavailable_fields" => include("caveats", "autobump"))
    expect { described_class.new(["--cask", "--json=v2", "demo"]).run }
      .to output(a_json_string(include("casks" => [expected]))).to_stdout
  end

  def tty_info(*args)
    allow_any_instance_of(StringIO).to receive(:tty?).and_return(true)
    described_class.new(args)
  end

  def info_testball(homepage: true, dependency: nil)
    formula("testball") do
      T.bind(self, T.class_of(Formula))
      url "https://brew.sh/testball-0.1.tar.gz"
      homepage "https://brew.sh/testball" if homepage
      desc "Some test"
      depends_on dependency if dependency
    end
  end

  def stub_formula_info(info, formula)
    allow(info).to receive(:github_info).with(formula).and_return("https://example.com/testball.rb")
    allow(formula).to receive_messages(core_formula?: false, missing_library_linkage: [[], Set.new])
  end

  def keg_tab(keg_path)
    keg_path.mkpath
    tab = Tab.empty
    tab.tabfile = keg_path/AbstractTab::FILENAME
    tab
  end

  # Another tap only owns a keg while it still provides the formula.
  def provide_tap_formula(tap_name, name)
    write_test_file(Tap.fetch(tap_name).new_formula_path(name), "")
  end

  def write_runtime_tab(keg_path, dependencies)
    tab = keg_tab(keg_path)
    tab.runtime_dependencies = dependencies
    tab.write
  end

  def stub_dependent(name, dependency)
    stub_formula_loader(formula(name) do
      T.bind(self, T.class_of(Formula))
      url "https://brew.sh/#{name}-1.0.tar.gz"
      depends_on dependency
    end)
  end

  def installed_info_formula
    test_formula = info_testball(homepage: false)
    (HOMEBREW_CELLAR/"testball/0.1").mkpath
    test_formula
  end

  def stub_cask_receipt(cask, tabfile)
    allow(Cask::Caskroom).to receive(:casks).and_return([cask])
    allow(Cask::Tab).to receive(:for_cask).with(cask).and_return(
      Cask::Tab.new(source: { "tap" => "homebrew/cask" }, tabfile:),
    )
  end

  def installed_info_cask
    cask = Cask::Cask.new("local-transmission") do
      version "2.61"
      name "Transmission"
      desc "BitTorrent client"
      url "https://example.com/local-transmission.zip"
    end
    allow(cask).to receive(:installed_version).and_return("2.61")
    cask
  end

  it_behaves_like "parseable arguments"

  context "with a freshly loaded command" do
    let(:command_result) do
      Open3.capture3(
        *HOMEBREW_RUBY_EXEC_ARGS,
        "-I", $LOAD_PATH.join(File::PATH_SEPARATOR),
        "-rglobal", "-rcmd/info",
        "-e", <<~RUBY
          deferred = %w[
            cask/cask.rb extend/ENV/super.rb missing_formula.rb os/third_party_homebrew.rb unpack_strategy.rb
          ].map { |path| HOMEBREW_LIBRARY_PATH/path }
          require "formula"
          puts $LOADED_FEATURES & deferred.map(&:to_s)
        RUBY
      )
    end

    it "defers code that is only needed to install, build or handle casks and missing formulae" do
      stdout, stderr, status = command_result
      expect([stdout, stderr, status.success?]).to eq(["", "", true])
    end
  end

  describe "#formula_conflicts" do
    subject(:command) { described_class.new([]) }

    let(:test_formula) do
      formula("testball") do
        T.bind(self, T.class_of(Formula))
        url "https://example.com/testball-1.0.tar.gz"
        conflicts_with "zlib", because: "both install the same library"
        conflicts_with "alias"
        conflicts_with "missing"
      end
    end

    before do
      allow(Formulary).to receive(:factory).with("zlib").and_return(
        instance_double(Formula, full_name: "user/tap/zlib", any_version_installed?: false),
      )
      allow(Formulary).to receive(:factory).with("alias").and_return(test_formula)
      allow(Formulary).to receive(:factory).with("missing").and_raise(FormulaUnavailableError.new("missing"))
    end

    it "sorts qualified names, preserves reasons and omits aliases of the formula itself" do
      expect(command.formula_conflicts(test_formula))
        .to eq([[], ["missing", "user/tap/zlib (because both install the same library)"]])
    end

    it "returns no conflicts when none are declared" do
      allow(test_formula).to receive(:conflicts).and_return([])

      expect(command.formula_conflicts(test_formula)).to eq([[], []])
    end
  end

  context "with a shadowed formula" do
    let(:test_formula) do
      formula("testball") do
        T.bind(self, T.class_of(Formula))
        url "https://example.com/testball-1.0.tar.gz"
        desc "Test formula"
        homepage "https://example.com/"
        license "MIT"
      end
    end

    let(:summary) do
      Utils::InfoDisplay.package_summary(
        formula_or_cask:     test_formula,
        title:               Utils::InfoDisplay::Title.new(version: "1.0", stable: true, installed: true),
        shadowed_by:         "homebrew/core",
        aliases:             ["tball"],
        old_names:           ["old-testball"],
        conflicts:           ["other"],
        installation_status: ["Installed (on request)"],
        source_url:          "https://github.com/user/repo/blob/HEAD/Formula/t/testball.rb",
        license:             test_formula.license,
        installed_versions:  [],
        verbose:             false,
      )
    end

    before do
      allow(test_formula).to receive(:tap).and_return(Tap.fetch("example/tools"))
      allow(Utils::InfoDisplay).to receive(:metadata_lines).with(test_formula, installed: true)
                                                           .and_return(["Pinned: 1.0"])
    end

    it "formats the common package summary" do
      expect(summary).to eq([
        "==> testball: stable 1.0 (Formula)",
        Formatter.warning("`testball` shadows `homebrew/core/testball`.", label: "Warning"),
        "Test formula",
        Formatter.url("https://example.com/"),
        "Aliases: tball",
        "Old Names: old-testball",
        "Conflicts with:\n  other",
        "Installed (on request)",
        "Tap: example/tools",
        "From: #{Formatter.url("https://github.com/user/repo/blob/HEAD/Formula/t/testball.rb")}",
        "License: MIT",
        "Pinned: 1.0",
      ].join("\n"))
    end
  end

  context "when an installed cask is no longer available", :no_api do
    before do
      (Cask::Caskroom.path/"removed-cask/1.0").mkpath
      path = Cask::Caskroom.path/"removed-cask/.metadata/1.0/20250101000000.000/Casks/removed-cask.rb"
      path.dirname.mkpath
      path.write <<~RUBY
        cask "removed-cask" do
          version "1.0"
          sha256 :no_check
          url "https://example.com/removed-cask-1.0.zip"
          homepage "https://example.com/"
        end
      RUBY
    end

    test_each([[], ["--json=v2"], ["--sizes"]]) do |flags|
      it "shows the installed cask with #{flags.inspect}" do
        expect { described_class.new(["--cask", "removed-cask", *flags]).run }
          .to output(/removed-cask/).to_stdout
      end
    end
  end

  it "prints as json with the --json=v1 flag" do
    test_formula = info_testball(homepage: false)
    info = described_class.new(["--json=v1", "testball"])
    allow(info.args.named).to receive(:to_formulae_and_casks_and_unavailable).and_return([test_formula])

    expect { info.run }
      .to output(a_json_string).to_stdout.and not_to_output.to_stderr
  end

  it "prints Formula and Cask JSON with the --json=v2 flag", :cask, :integration_test do
    setup_test_formula "testball"

    expect { brew "info", "testball", "local-caffeine", "--json=v2" }
      .to output(a_json_string).to_stdout
      .and not_to_output.to_stderr
      .and be_a_success
  end

  context "when two taps provide the same cask token", :cask, :trust_store do
    include_context "with a cask installed from a third-party tap"

    it "shows the installed fork for a bare name and honours a qualified core name" do
      expect { described_class.new(["--quiet", "--cask", "pharo", "homebrew/cask/pharo"]).run }
        .to output(/#{fork_name}:.*Installed: 1\.2\.3.*==> pharo: Core cask.*Not installed/m).to_stdout
    end

    it "warns when the installed cask shadows the core cask" do
      expect { described_class.new(["--cask", "pharo"]).run }
        .to output(%r{Warning: `pharo` shadows `homebrew/cask/pharo`}).to_stdout
    end

    it "titles the installed fork and the shadowed core cask by their qualified names" do
      expect { described_class.new(["--cask", "pharo", "homebrew/cask/pharo"]).run }.to output(<<~EOS).to_stdout
        ==> #{fork_name} (Pharo): 1.2.3 (Cask)
        Warning: `pharo` shadows `homebrew/cask/pharo`.
        Cask from a third-party tap
        https://brew.sh/
        Installed (on request)
        Tap: third-party/tap
        From: https://github.com/third-party/homebrew-tap/blob/HEAD/Casks/pharo.rb
        ==> Installed Versions
        #{fork_name} 1.2.3 (0B)
        ==> Apps
        ThirdParty.app

        ==> homebrew/cask/pharo: 1.0 (Cask)
        Core cask
        Not installed
        From: https://github.com/Homebrew/homebrew-cask/blob/HEAD/Casks/p/pharo.rb
        ==> Installed Versions
        #{fork_name} 1.2.3 (0B)
        ==> Apps
        Pharo.app
      EOS
    end

    it "shows the installed fork's size for a bare name" do
      expect { described_class.new(["--sizes", "--cask", "pharo"]).run }.to output(/#{fork_name} +0B/).to_stdout
    end

    it "attributes a pin to its installed cask" do
      allow_any_instance_of(StringIO).to receive(:tty?).and_return(true)
      Cask::CaskLoader.load(fork_name).pin

      expect { described_class.new(["--cask", "homebrew/cask/pharo"]).run }.not_to output(/Pinned:/).to_stdout
    end

    it "identifies the installed version by full name in JSON" do
      expect { described_class.new(["--json=v2", "--cask", "pharo", "homebrew/cask/pharo"]).run }
        .to output(satisfy { |s|
          JSON.parse(s).fetch("casks").to_h { |cask| cask.values_at("full_token", "installed") } ==
            { "pharo" => nil, fork_name => "1.2.3" }
        }).to_stdout
    end
  end

  def expect_formula_json(*args)
    formula_only = satisfy do |output|
      json = JSON.parse(output)
      json.fetch("formulae").length == 1 && json.fetch("casks").empty?
    end
    expect { described_class.new(["--json=v2", *args, "--formula"]).run }
      .to output(formula_only).to_stdout.and not_to_output.to_stderr
  end

  it "does not include installed casks in formula JSON", :aggregate_failures do
    formula = installed_info_formula
    allow(Formula).to receive(:installed).and_return([formula])
    expect(Cask::Caskroom).not_to receive(:casks)
    expect_formula_json("--installed")
  end

  it "does not include casks in formula JSON for all packages", :aggregate_failures do
    formula = installed_info_formula
    allow(Formula).to receive(:all).and_return([formula])
    expect(Cask::Cask).not_to receive(:all)
    expect_formula_json
  end

  context "with installed formulae" do
    before do
      dir = mktmpdir
      tabfile = dir/AbstractTab::FILENAME
      tabfile.write("{}")
      formula = installed_info_formula

      allow(Formula).to receive(:installed).and_return([formula])
      allow(Tab).to receive(:for_formula)
        .with(formula)
        .and_return(Tab.new(installed_on_request: true, source: { "tap" => "homebrew/core" }, tabfile:))
      allow(Cask::Caskroom).to receive(:casks).and_return([])
    end

    it "prints a human-readable inventory" do
      expected_output = <<~EOS
        ==> testball: Some test
        Formula from homebrew/core
        Installed: 0.1 (on request)
      EOS
      expect { described_class.new(["--installed"]).run }
        .to output(expected_output).to_stdout.and not_to_output.to_stderr
    end
  end

  context "with installed casks" do
    before do
      dir = mktmpdir
      tabfile = dir/AbstractTab::FILENAME
      tabfile.write("{}")
      cask = installed_info_cask

      allow(Formula).to receive(:installed).and_return([])
      allow(Cask::Caskroom).to receive(:casks).and_return([cask])
      allow(Cask::Tab).to receive(:for_cask).with(cask).and_return(
        Cask::Tab.new(installed_on_request: false, source: { "tap" => "homebrew/cask" }, tabfile:),
      )
    end

    it "prints a human-readable inventory" do
      expected_output = <<~EOS
        ==> local-transmission: (Transmission) BitTorrent client
        Cask from homebrew/cask
        Installed: 2.61 (dependency)
      EOS
      expect { described_class.new(["--installed"]).run }
        .to output(expected_output).to_stdout.and not_to_output.to_stderr
    end
  end

  context "with a missing cask description" do
    before do
      tabfile = write_test_file(mktmpdir/AbstractTab::FILENAME, "{}")
      cask = Cask::Cask.new("no-description") do
        version "1.0"
        name "No Description"
        url "https://example.com/no-description.zip"
      end
      allow(cask).to receive(:installed_version).and_return("1.0")

      allow(Formula).to receive(:installed).and_return([])
      stub_cask_receipt(cask, tabfile)
    end

    it "omits the description from the installed inventory" do
      expected_output = <<~EOS
        ==> no-description
        Cask from homebrew/cask
        Installed: 1.0
      EOS
      expect { described_class.new(["--installed"]).run }
        .to output(expected_output).to_stdout.and not_to_output.to_stderr
    end
  end

  context "when receipt intent is unavailable" do
    before do
      tabfile = write_test_file(mktmpdir/AbstractTab::FILENAME, "{}")
      formula = installed_info_formula
      cask = installed_info_cask

      allow(Formula).to receive(:installed).and_return([formula])
      allow(Tab)
        .to receive(:for_formula).with(formula).and_return(Tab.new(source: { "tap" => "homebrew/core" }, tabfile:))
      stub_cask_receipt(cask, tabfile)
    end

    it "omits install reason" do
      expected_output = <<~EOS
        ==> testball: Some test
        Formula from homebrew/core
        Installed: 0.1

        ==> local-transmission: (Transmission) BitTorrent client
        Cask from homebrew/cask
        Installed: 2.61
      EOS
      expect { described_class.new(["--installed"]).run }
        .to output(expected_output).to_stdout.and not_to_output.to_stderr
    end
  end

  context "with interactive inventory output" do
    before do
      allow_any_instance_of(StringIO).to receive(:tty?).and_return(true)
      dir = mktmpdir
      tabfile = dir/AbstractTab::FILENAME
      tabfile.write("{}")
      formula = installed_info_formula

      allow(Formula).to receive(:installed).and_return([formula])
      allow(Tab).to receive(:for_formula)
        .with(formula)
        .and_return(Tab.new(installed_on_request: true, source: { "tap" => "homebrew/core" }, tabfile:))
      allow(Cask::Caskroom).to receive(:casks).and_return([])
    end

    it "marks installed formulae" do
      expect { described_class.new(["--installed"]).run }
        .to output(/testball .*✔.*: Some test/).to_stdout.and not_to_output.to_stderr
    end
  end

  context "with verbose installed inventory output" do
    let!(:info) { described_class.new(["--verbose", "--installed"]) }

    let!(:test_formula) { installed_info_formula }

    let!(:cask) { installed_info_cask }

    before do
      allow(Formula).to receive(:installed).and_return([test_formula])
      allow(Cask::Caskroom).to receive(:casks).and_return([cask])
    end

    it "prints full information", :aggregate_failures do
      expect(info).to receive(:info_formula).with(test_formula, shadowed_by: nil)
      expect(info).to receive(:info_cask).with(cask, shadowed_by: nil)

      expect { info.run }
        .to output("\n").to_stdout
        .and not_to_output.to_stderr
    end
  end

  context "with verbose inventory summaries" do
    let(:casks) do
      %w[example example@dev].map do |token|
        cask = Cask::Cask.new(token) { version "1.0" }
        (Cask::Caskroom.path/token/"1.0").mkpath
        allow(cask).to receive_messages(installed?: true, installed_version: "1.0", outdated?: false)
        cask
      end
    end

    before do
      allow(Cask::Tab).to receive(:for_cask).and_return(Cask::Tab.empty)
      allow(Cask::Info).to receive(:repo_url).and_return(nil)
    end

    it "uses matching casks in each summary", :aggregate_failures do
      expect(Cask::Caskroom).to receive(:casks).with(no_args).once.and_return(casks)
      expect(Cask::Caskroom).to receive(:casks).with(tokens: contain_exactly("example", "example@dev"))
                                               .twice
                                               .and_return(casks)
      expect { described_class.new(["--installed", "--cask", "--verbose"]).run }.to output(<<~EOS).to_stdout
        ==> example: 1.0 (Cask)
        Installed (as dependency)
        ==> Installed Versions
        example     1.0 (0B)
          Caskroom: #{Cask::Caskroom.path}/example/1.0
        example@dev 1.0 (0B)
          Caskroom: #{Cask::Caskroom.path}/example@dev/1.0

        ==> example@dev: 1.0 (Cask)
        Installed (as dependency)
        ==> Installed Versions
        example     1.0 (0B)
          Caskroom: #{Cask::Caskroom.path}/example/1.0
        example@dev 1.0 (0B)
          Caskroom: #{Cask::Caskroom.path}/example@dev/1.0
      EOS
    end
  end

  context "with quiet formula output" do
    let!(:info) { described_class.new([]) }

    it "uses the slim inventory format" do
      formula = info_testball(homepage: false)
      allow(info).to receive(:github_info).with(formula).and_return("https://example.com/testball.rb")

      expected_output = <<~EOS
        ==> testball: Some test
        Formula from https://example.com/testball.rb
        Not installed
      EOS
      expect { info.info_formula_summary(formula) }
        .to output(expected_output).to_stdout.and not_to_output.to_stderr
    end
  end

  it "uses slim formula information when quiet is passed", :aggregate_failures do
    test_formula = info_testball(homepage: false)
    info = described_class.new(["--quiet", "testball"])
    allow(info.args.named).to receive(:to_formulae_and_casks_and_unavailable).and_return([test_formula])

    expect(info).to receive(:info_formula_summary).with(test_formula)
    expect { info.run }.to not_to_output.to_stderr
  end

  describe "complete formula information" do
    let(:test_formula) do
      formula("testball") do
        T.bind(self, T.class_of(Formula))
        url "https://example.com/testball-1.0.tar.gz"
        homepage "https://example.com/testball"
        desc "A test formula"
        license "MIT"
      end
    end
    let(:keg_path) { HOMEBREW_CELLAR/"testball/1.0" }
    # Default for Sorbet, overridden by each context.
    let(:info) { described_class.new([]) }

    before do
      (keg_path/"bin").mkpath
      (keg_path/"bin/testball").write("#!/bin/sh\n")
      (keg_path/"bin/testball").chmod(0755)
      tab = Tab.empty
      tab.tabfile = keg_path/AbstractTab::FILENAME
      tab.write

      allow(info).to receive(:github_info).with(test_formula).and_return("https://example.com/testball.rb")
      allow(test_formula).to receive_messages(
        core_formula?: false, missing_library_linkage: [[], Set.new], outdated?: false, versioned_formulae: [],
      )
      allow_any_instance_of(Keg).to receive(:abv).and_return("2 files, 1.1KB")
    end

    context "without --verbose" do
      let(:info) { described_class.new([]) }

      it "prints the complete output" do
        expected_output = <<~EOS
          ==> testball: stable 1.0 (Formula)
          A test formula
          https://example.com/testball
          Installed (as dependency)
          From: https://example.com/testball.rb
          License: MIT
          ==> Installed Versions
          testball 1.0 (2 files, 1.1KB)
        EOS
        expect { info.info_formula(test_formula) }
          .to output(expected_output).to_stdout
          .and not_to_output.to_stderr
      end
    end

    context "with --verbose" do
      let(:info) { described_class.new(["--verbose"]) }

      it "prints the complete output" do
        expected_output = <<~EOS
          ==> testball: stable 1.0 (Formula)
          A test formula
          https://example.com/testball
          Installed (as dependency)
          From: https://example.com/testball.rb
          License: MIT
          ==> Installed Kegs and Versions
          testball 1.0 (2 files, 1.1KB)
            Cellar: #{keg_path}
            Built from source
          ==> Binaries
          testball
        EOS
        expect { info.info_formula(test_formula) }
          .to output(expected_output).to_stdout
          .and not_to_output.to_stderr
      end
    end
  end

  context "for formulae" do
    let!(:info) { tty_info }

    let(:test_formula) do
      formula("testball") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/testball-0.1.tar.gz"
        homepage "https://brew.sh/testball"
        desc "Some test"

        option "with-foo", "Build with foo"
      end
    end

    it "prints inline summary information" do
      stub_formula_info(info, test_formula)

      expect { info.info_formula(test_formula) }
        .to output(/Installs from source: yes/).to_stdout
        .and not_to_output(/Metadata/).to_stdout
        .and not_to_output(/supports macOS and Linux/).to_stdout.and not_to_output.to_stderr
    end
  end

  context "with a deprecated formula" do
    let!(:info) { described_class.new([]) }

    let(:test_formula) do
      formula("testball") do
        T.bind(self, T.class_of(Formula))
        url "https://example.com/testball-1.0.tar.gz"
        homepage "https://example.com/testball"
        desc "A test formula"
        conflicts_with "other"
      end
    end

    it "shows deprecation before aliases and conflicts" do
      allow(test_formula).to receive_messages(aliases: ["alias"], oldnames: [], core_formula?: false)
      allow(DeprecateDisable).to receive(:message).with(test_formula) { +"deprecated.\nReplacement:\n  example\n" }
      allow(info).to receive(:github_info).with(test_formula).and_return("https://example.com/testball.rb")

      expected_output = <<~EOS
        ==> testball: stable 1.0 (Formula)
        A test formula
        https://example.com/testball
        Deprecated.
        Replacement:
          example
        Aliases: alias
        Conflicts with:
          other
        Not installed
        From: https://example.com/testball.rb
      EOS
      expect { info.info_formula(test_formula) }.to output(expected_output).to_stdout
    end
  end

  test_each([
    ["macOS", true, false, MacOSRequirement],
    ["Linux", false, true, LinuxRequirement],
    ["generic OS", false, false, nil],
  ]) do |(os, macos, linux, requirement_class)|
    context "with an uninstalled formula without a bottle on #{os}" do
      let!(:info) { described_class.new([]) }

      let(:test_formula) do
        formula("testball") do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/testball-0.1.tar.gz"
          depends_on "builddep" => :build
        end
      end

      it "shows build dependencies" do
        allow(info).to receive(:github_info).with(test_formula).and_return("https://example.com/testball.rb")
        allow(Homebrew::SimulateSystem).to receive_messages(simulating_or_running_on_macos?: macos,
                                                            simulating_or_running_on_linux?: linux)
        allow(test_formula).to receive_messages(requirements:  requirement_class ? [requirement_class.new] : [],
                                                incompatible?: false)

        expect { info.info_formula(test_formula) }
          .to output(/Build \(1\): builddep/).to_stdout
      end
    end
  end

  context "with a resolved conflict" do
    let!(:info) { described_class.new([]) }

    let(:test_formula) do
      formula("testball") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/testball-0.1.tar.gz"
        conflicts_with "other"
      end
    end

    before do
      allow(info).to receive(:github_info).with(test_formula).and_return("https://example.com/testball.rb")
      other = formula("other", url: "https://brew.sh/other-0.1.tar.gz")
      allow(other).to receive(:full_name).and_return("someuser/tap/other")
      allow(Formulary).to receive(:factory).with("other").and_return(other)
    end

    it "shows the conflict by its full name" do
      expect { info.info_formula(test_formula) }
        .to output(%r{Conflicts with:\n  someuser/tap/other}).to_stdout
    end
  end

  context "with installed conflicts" do
    let!(:info) { described_class.new([]) }

    let(:md5sha1sum) do
      formula("md5sha1sum") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/md5sha1sum-0.9.5.tar.gz"
        conflicts_with "b2sum"
        conflicts_with "coreutils", because: "both install `md5sum` and `sha1sum` binaries"
      end
    end

    before do
      allow(info).to receive(:github_info).with(md5sha1sum).and_return("https://example.com/md5sha1sum.rb")
      allow(md5sha1sum).to receive(:core_formula?).and_return(false)
    end

    it "lists only installed conflicts under their own heading" do
      allow(Formulary).to receive(:factory) do |name|
        instance_double(Formula, full_name: name, any_version_installed?: name == "coreutils")
      end

      expect { info.info_formula(md5sha1sum) }.to output(<<~EOS).to_stdout
        ==> md5sha1sum: stable 0.9.5 (Formula)
        Conflicts with installed:
          coreutils (because both install `md5sum` and `sha1sum` binaries)
        Not installed
        From: https://example.com/md5sha1sum.rb
      EOS
    end
  end

  context "with a stale conflict that resolves to the formula itself" do
    let!(:info) { described_class.new([]) }

    let(:test_formula) do
      formula("testball") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/testball-0.1.tar.gz"
        conflicts_with "testball"
      end
    end

    it "omits the conflict" do
      allow(info).to receive(:github_info).with(test_formula).and_return("https://example.com/testball.rb")
      allow(Formulary).to receive(:factory).with("testball").and_return(test_formula)

      expect { info.info_formula(test_formula) }.not_to output(/Conflicts with:/).to_stdout
    end
  end

  context "with `(deprecated)` in the title" do
    let!(:info) { tty_info }

    let(:test_formula) do
      formula("testball") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/testball-0.1.tar.gz"
        desc "Some test"
        deprecate! date: "2024-01-01", because: :versioned_formula
      end
    end

    it "marks a deprecated formula" do
      stub_formula_info(info, test_formula)

      expect { info.info_formula(test_formula) }
        .to output(/==> .*testball.*\(deprecated\):/).to_stdout
        .and not_to_output.to_stderr
    end
  end

  context "with `(disabled)` in the title" do
    let!(:info) { tty_info }

    let(:test_formula) do
      formula("testball") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/testball-0.1.tar.gz"
        desc "Some test"
        disable! date: "2024-01-01", because: :unmaintained
      end
    end

    it "marks a disabled formula" do
      stub_formula_info(info, test_formula)

      expect { info.info_formula(test_formula) }
        .to output(/==> .*testball.*\(disabled\):/).to_stdout
        .and not_to_output.to_stderr
    end
  end

  context "with `(removed from tap)` in the title" do
    let(:info) { described_class.new([]) }

    let(:test_formula) { installed_info_formula }

    before do
      allow_any_instance_of(StringIO).to receive(:tty?).and_return(true)
      allow_any_instance_of(Keg).to receive(:deleted_formula?).and_return(true)

      info
      test_formula
      (HOMEBREW_CELLAR/"testball/0.1"/AbstractTab::FILENAME).write({ source: { tap: "homebrew/core" } }.to_json)
      stub_formula_info(info, test_formula)
    end

    it "marks an installed formula removed from its tap" do
      expect { info.info_formula(test_formula) }
        .to output(/==> .*testball.*\(removed from tap\):/).to_stdout
        .and not_to_output.to_stderr
    end
  end

  context "when its keg came from another tap" do
    before do
      allow_any_instance_of(StringIO).to receive(:tty?).and_return(true)
      allow_any_instance_of(Keg).to receive(:deleted_formula?).and_return(true)
    end

    it "does not mark a formula as removed from tap" do
      info = described_class.new([])
      formula = installed_info_formula
      (HOMEBREW_CELLAR/"testball/0.1"/AbstractTab::FILENAME).write({ source: { tap: "alice/tools" } }.to_json)
      stub_formula_info(info, formula)

      expect { info.info_formula(formula) }.not_to output(/removed from tap/).to_stdout
    end
  end

  context "without a tap as removed from tap" do
    before do
      allow_any_instance_of(StringIO).to receive(:tty?).and_return(true)
      allow_any_instance_of(Keg).to receive(:deleted_formula?).and_return(true)
    end

    it "does not mark an installed formula" do
      info = described_class.new([])
      formula = installed_info_formula
      allow(info).to receive(:github_info).with(formula).and_return("https://example.com/testball.rb")
      allow(formula).to receive_messages(core_formula?: false, missing_library_linkage: [[], Set.new],
                                         tap: nil, versioned_formulae: [])

      expect { info.info_formula(formula) }.not_to output(/removed from tap/).to_stdout
    end
  end

  context "for an unqualified and a qualified input that resolve to the same shadowed formula" do
    let!(:info) { described_class.new([]) }

    before do
      core = installed_info_formula
      keg_path = HOMEBREW_CELLAR/"testball/0.1"
      tab = Tab.empty
      tab.tabfile = keg_path/AbstractTab::FILENAME
      tab.source["tap"] = "ataraxy-labs/tap"
      tab.write
      provide_tap_formula("ataraxy-labs/tap", "testball")
      allow(core).to receive(:tap).and_return(Tap.fetch("homebrew/core"))
      installed = formula("testball", url: "https://brew.sh/testball-0.1.tar.gz")
      allow(installed).to receive_messages(tap: Tap.fetch("ataraxy-labs/tap"), full_name: "ataraxy-labs/tap/testball",
                                           outdated?: false)
      allow(Formulary).to receive(:factory).with("ataraxy-labs/tap/testball").and_return(installed)
      allow(info).to receive(:github_info).and_return("https://example.com/testball.rb")
      allow_any_instance_of(Keg).to receive(:abv).and_return("1 file, 1KB")
      allow(info.args.named).to receive_messages(
        downcased_unique_named:                ["testball", "homebrew/core/testball"],
        to_formulae_and_casks_and_unavailable: [core, core],
      )
    end

    it "shows separate blocks" do
      expect { info.print_info }.to output(<<~EOS).to_stdout
        ==> ataraxy-labs/tap/testball: stable 0.1 (Formula)
        Warning: `testball` shadows `homebrew/core/testball`.
        Installed (as dependency)
        Tap: ataraxy-labs/tap
        From: https://example.com/testball.rb
        ==> Installed Versions
        ataraxy-labs/tap/testball 0.1 (1 file, 1KB)

        ==> homebrew/core/testball: stable 0.1 (Formula)
        Some test
        Not installed
        From: https://example.com/testball.rb
        ==> Installed Versions
        ataraxy-labs/tap/testball 0.1 (1 file, 1KB)
      EOS
    end
  end

  it "reports an unavailable name without raising" do
    info = described_class.new([])
    error = FormulaOrCaskUnavailableError.new("nonexistent-formula")
    allow(info.args.named).to receive_messages(
      downcased_unique_named:                ["nonexistent-formula"],
      to_formulae_and_casks_and_unavailable: [error],
    )

    expect { info.print_info }
      .to output(/No available formula or cask with the name "nonexistent-formula"/).to_stderr
  end

  context "when the keg belongs to another tap" do
    let!(:info) { described_class.new([]) }

    let!(:test_formula) { installed_info_formula }

    before do
      keg_path = HOMEBREW_CELLAR/"testball/0.1"
      tab = Tab.empty
      tab.tabfile = keg_path/AbstractTab::FILENAME
      tab.source["tap"] = "ataraxy-labs/tap"
      tab.write
      provide_tap_formula("ataraxy-labs/tap", "testball")
      allow(test_formula).to receive(:tap).and_return(Tap.fetch("homebrew/core"))
      allow(info).to receive(:github_info).with(test_formula).and_return("https://example.com/testball.rb")
      shadowing = formula("testball", url: "https://brew.sh/testball-0.1.tar.gz")
      allow(shadowing).to receive_messages(tap: Tap.fetch("ataraxy-labs/tap"), full_name: "ataraxy-labs/tap/testball")
      allow(Formulary).to receive(:factory).with("ataraxy-labs/tap/testball").and_return(shadowing)
    end

    it "qualifies the name, reports not installed and shows the shadowing keg" do
      expect { info.info_formula(test_formula) }
        .to output(%r{homebrew/core/testball.*Not installed.*ataraxy-labs/tap/testball}m).to_stdout
    end
  end

  context "with an install receipt naming another tap" do
    let!(:info) { described_class.new([]) }

    let!(:test_formula) { installed_info_formula }

    before do
      keg_path = HOMEBREW_CELLAR/"testball/0.1"
      tab = Tab.empty
      tab.tabfile = keg_path/AbstractTab::FILENAME
      tab.source["tap"] = "ataraxy-labs/tap"
      tab.write
      provide_tap_formula("ataraxy-labs/tap", "testball")
    end

    it "reloads the formula from that tap and reports the shadowing tap" do
      shadowing_tap = Tap.fetch("homebrew/core")
      allow(test_formula).to receive(:tap).and_return(shadowing_tap)
      keg_formula = formula("testball", url: "https://brew.sh/testball-0.1.tar.gz")
      allow(Formulary).to receive(:factory).with("ataraxy-labs/tap/testball").and_return(keg_formula)

      expect(info.installed_resolution(test_formula)).to eq([keg_formula, shadowing_tap])
    end

    it "keeps the formula when the one from that tap cannot be loaded" do
      allow(test_formula).to receive(:tap).and_return(Tap.fetch("homebrew/core"))
      allow(Formulary).to receive(:factory).with("ataraxy-labs/tap/testball")
                                           .and_raise(FormulaUnavailableError.new("ataraxy-labs/tap/testball"))

      expect(info.installed_resolution(test_formula)).to eq([test_formula, nil])
    end
  end

  context "when it differs from the formula (installed via alias)" do
    let!(:info) { described_class.new([]) }

    let!(:test_formula) { installed_info_formula }

    before do
      tab = Tab.new(source: { "tap" => "stripe/stripe-cli" })
      provide_tap_formula("stripe/stripe-cli", "stripe")
      keg = instance_double(Keg, name: "stripe", tab:)
      allow(test_formula).to receive_messages(tap: Tap.fetch("homebrew/core"), installed_kegs: [keg])
    end

    it "resolves the keg's own name" do
      keg_formula = formula("stripe", url: "https://brew.sh/stripe-1.0.tar.gz")
      allow(Formulary).to receive(:factory).with("stripe/stripe-cli/stripe").and_return(keg_formula)

      expect(info.installed_resolution(test_formula)).to eq([keg_formula, Tap.fetch("homebrew/core")])
    end
  end

  context "when the install receipt has no tap" do
    let!(:info) { described_class.new([]) }

    let!(:test_formula) { installed_info_formula }

    it "returns the original formula and no shadowing tap" do
      keg_path = HOMEBREW_CELLAR/"testball/0.1"
      tab = Tab.empty
      tab.tabfile = keg_path/AbstractTab::FILENAME
      tab.write

      expect(info.installed_resolution(test_formula)).to eq([test_formula, nil])
    end
  end

  context "when the install receipt's tap matches" do
    let!(:info) { described_class.new([]) }

    let!(:test_formula) { installed_info_formula }

    before do
      keg_path = HOMEBREW_CELLAR/"testball/0.1"
      tab = Tab.empty
      tab.tabfile = keg_path/AbstractTab::FILENAME
      tab.source["tap"] = "homebrew/core"
      tab.write

      allow(test_formula).to receive(:tap).and_return(Tap.fetch("homebrew/core"))
    end

    it "returns the original formula and no shadowing tap" do
      expect(info.installed_resolution(test_formula)).to eq([test_formula, nil])
    end
  end

  it "warns about a shadowing tap when info_formula is given one" do
    info = described_class.new([])
    formula = formula("testball", url: "https://brew.sh/testball-0.1.tar.gz")
    stub_formula_info(info, formula)

    expect { info.info_formula(formula, shadowed_by: Tap.fetch("homebrew/core")) }
      .to output(%r{Warning: `testball` shadows `homebrew/core/testball`}).to_stdout.and not_to_output.to_stderr
  end

  context "with --json and an unqualified formula name" do
    let!(:info) { described_class.new(["--json", "testball"]) }

    before do
      shadowed_formula = installed_info_formula

      keg_path = HOMEBREW_CELLAR/"testball/0.1"
      tab = keg_tab(keg_path)
      tab.source["tap"] = "ataraxy-labs/tap"
      tab.write
      provide_tap_formula("ataraxy-labs/tap", "testball")

      allow(shadowed_formula).to receive(:tap).and_return(Tap.fetch("homebrew/core"))
      installed_formula = formula("testball", url: "https://brew.sh/testball-0.1.tar.gz")
      allow(installed_formula).to receive(:tap).and_return(Tap.fetch("ataraxy-labs/tap"))
      allow(info.args.named).to receive(:to_formulae_and_casks_and_unavailable).and_return([shadowed_formula])
      allow(Formulary).to receive(:factory).with("ataraxy-labs/tap/testball").and_return(installed_formula)
    end

    it "uses the installed tap" do
      expect { info.run }.to output(satisfy { |json| JSON.parse(json).first["tap"] == "ataraxy-labs/tap" }).to_stdout
    end
  end

  context "without swapping" do
    let!(:info) { described_class.new(["--json", "homebrew/core/testball"]) }

    let(:test_output) { +"" }

    before do
      formula = installed_info_formula

      keg_path = HOMEBREW_CELLAR/"testball/0.1"
      tab = Tab.empty
      tab.tabfile = keg_path/AbstractTab::FILENAME
      tab.source["tap"] = "ataraxy-labs/tap"
      tab.write
      provide_tap_formula("ataraxy-labs/tap", "testball")

      allow(formula).to receive(:tap).and_return(Tap.fetch("homebrew/core"))
      allow(info.args.named).to receive(:to_formulae_and_casks_and_unavailable).and_return([formula])
    end

    it "--json honours a tap-qualified input", :aggregate_failures do
      expect { info.run }.to output(satisfy { |s|
        test_output << s
        true
      }).to_stdout
      expect(JSON.parse(test_output).first.values_at("tap", "installed")).to eq(["homebrew/core", []])
    end
  end

  describe "the Dependencies section" do
    let!(:info) { tty_info }

    let!(:test_formula) { info_testball(dependency: "bar") }

    before do
      # Simulate an installed keg with tab runtime dependencies
      write_runtime_tab(HOMEBREW_CELLAR/"testball/0.1", [
        { "full_name" => "installed-dep", "version" => "1.0" },
        { "full_name" => "missing-dep", "version" => "2.0" },
      ])

      # Create a rack for the installed dependency
      keg_tab(HOMEBREW_CELLAR/"installed-dep/1.0").write

      # Create a dependent keg whose tab references testball
      write_runtime_tab(HOMEBREW_CELLAR/"some-dependent/1.0", [
        { "full_name" => "testball", "version" => "0.1" },
      ])

      stub_formula_info(info, test_formula)
      allow(test_formula).to receive(:outdated?).and_return(false)
      allow(test_formula.deps.required.first).to receive(:satisfied?).and_return(true)
    end

    it "prints required, recursive runtime and dependent counts" do
      expected_output = Regexp.new(<<~EOS.chomp)
        ==> Dependencies
        Required \\(1\\): .*bar.*
        Recursive Runtime \\(2\\): 1 installed .*✔, 1 missing .*✘
        Dependents: 1
      EOS
      expect { info.info_formula(test_formula) }
        .to output(expected_output).to_stdout.and not_to_output(/^Dependencies: /).to_stdout
        .and not_to_output.to_stderr
    end
  end

  context "with --verbose and installed dependents" do
    let!(:info) { tty_info("--verbose") }

    let!(:test_formula) { info_testball }

    before do
      keg_tab(HOMEBREW_CELLAR/"testball/0.1").write

      %w[some-dependent another-dependent].each do |dependent_name|
        dependent_tab = keg_tab(HOMEBREW_CELLAR/"#{dependent_name}/1.0")
        dependent_tab.runtime_dependencies = [
          { "full_name" => "testball", "version" => "0.1" },
        ]
        dependent_tab.write
      end

      stub_formula_info(info, test_formula)
    end

    it "lists them inline under Dependencies" do
      expect { info.info_formula(test_formula) }
        .to output(/^Dependents \(2\): another-dependent, some-dependent$/).to_stdout
        .and not_to_output(/^Dependents: /).to_stdout.and not_to_output.to_stderr
    end
  end

  context "with dependents built from source" do
    let!(:info) { tty_info("--verbose") }

    let(:test_formula) { info_testball }

    before do
      stub_formula_loader test_formula

      keg_tab(HOMEBREW_CELLAR/"testball/0.1").write

      { "source-dependent" => false, "bottle-dependent" => true }.each do |dependent_name, poured_from_bottle|
        stub_dependent(dependent_name, { "testball" => :build })
        dependent_tab = keg_tab(HOMEBREW_CELLAR/"#{dependent_name}/1.0")
        dependent_tab.poured_from_bottle = poured_from_bottle
        dependent_tab.write
      end

      stub_formula_info(info, test_formula)
    end

    it "lists installed dependents that need the formula to build" do
      expect { info.info_formula(test_formula) }
        .to output(/^Build dependents \(1\): source-dependent$/).to_stdout
        .and not_to_output(/^Dependents/).to_stdout.and not_to_output.to_stderr
    end
  end

  context "with a receipt using another name of the formula" do
    let!(:info) { tty_info("--verbose") }

    let!(:test_formula) do
      formula("testball@2", url: "https://brew.sh/testball-2.0.tar.gz") do
        T.bind(self, T.class_of(Formula))
        homepage "https://brew.sh/testball"
        desc "Some test"
      end
    end

    before do
      keg_tab(HOMEBREW_CELLAR/"testball/1.0").write

      {
        "alias-dependent"     => "testball",
        "oldname-dependent"   => "old-testball",
        "qualified-dependent" => "homebrew/core/testball",
        "other-dependent"     => "other-formula",
      }.each do |dependent_name, dependency_name|
        write_runtime_tab(HOMEBREW_CELLAR/"#{dependent_name}/1.0", [
          { "full_name" => dependency_name, "version" => "1.0" },
        ])
      end

      allow(info).to receive(:github_info).with(test_formula).and_return("https://example.com/testball.rb")
      allow(test_formula).to receive_messages(aliases: ["testball"], core_formula?: false,
                                              missing_library_linkage: [[], Set.new], oldnames: ["old-testball"])
    end

    it "lists installed dependents" do
      expect { info.info_formula(test_formula) }
        .to output(/^Dependents \(3\): alias-dependent, oldname-dependent, qualified-dependent$/).to_stdout
        .and not_to_output.to_stderr
    end
  end

  context "for installed dependents whose receipts have no list" do
    let!(:info) { tty_info("--verbose") }

    let(:test_formula) { info_testball }

    before do
      stub_formula_loader test_formula

      keg_tab(HOMEBREW_CELLAR/"testball/0.1").write

      { "no-list-dependent" => nil, "stale-list-dependent" => [] }.each do |dependent_name, runtime_dependencies|
        stub_dependent(dependent_name, "testball")
        dependent_tab = keg_tab(HOMEBREW_CELLAR/"#{dependent_name}/1.0")
        dependent_tab.runtime_dependencies = runtime_dependencies
        dependent_tab.write
      end

      stub_formula_info(info, test_formula)
    end

    it "falls back to formula definitions only" do
      expect { info.info_formula(test_formula) }
        .to output(/^Dependents \(1\): no-list-dependent$/).to_stdout
        .and not_to_output.to_stderr
    end
  end

  it "skips installed dependents whose receipts have no list when their formula lookup is ambiguous" do
    keg_tab(HOMEBREW_CELLAR/"ambiguous-dependent/1.0").write

    allow(Formulary).to receive(:loader_for).and_call_original
    allow(Formulary).to receive(:loader_for).with("ambiguous-dependent", any_args)
                                            .and_raise(TapFormulaAmbiguityError.new("ambiguous-dependent", []))

    expect(described_class.installed_dependent_names(["testball"])).to be_empty
  end

  context "with malformed receipts" do
    before do
      malformed_keg_path = HOMEBREW_CELLAR/"malformed-dependent/1.0"
      malformed_keg_path.mkpath
      (malformed_keg_path/AbstractTab::FILENAME).write("{")

      dependent_tab = keg_tab(HOMEBREW_CELLAR/"valid-dependent/1.0")
      dependent_tab.runtime_dependencies = [{ "full_name" => "testball" }]
      dependent_tab.write
    end

    it "skips installed dependents" do
      expect(described_class.installed_dependent_names(["testball"])).to eq(["valid-dependent"])
    end
  end

  it "doesn't load the formulae of installed dependents whose receipts have a list" do
    tab = keg_tab(HOMEBREW_CELLAR/"dependent/1.0")
    tab.runtime_dependencies = [{ "full_name" => "testball" }]
    tab.write

    expect(Formulary).not_to receive(:from_keg)

    described_class.installed_dependent_names(["testball"])
  end

  context "for both dependents lines" do
    let(:info) { described_class.new([]) }

    let(:test_formula) { formula("testball", url: "https://brew.sh/testball-0.1.tar.gz") }

    before do
      allow($stdout).to receive(:tty?).and_return(true)

      info

      stub_formula_loader test_formula

      keg_tab(HOMEBREW_CELLAR/"testball/0.1").write

      stub_formula_info(info, test_formula)
    end

    it "looks up the installed kegs once" do
      expect(Keg).to receive(:from_rack).once.and_call_original

      info.info_formula(test_formula)
    end
  end

  context "when the list is missing" do
    let(:rack) { HOMEBREW_CELLAR/"dependent" }

    let(:keg_path) { rack/"1.0" }

    let(:keg) { Keg.new(keg_path) }

    let(:dependent_formula) do
      formula("dependent", path: keg_path/"dependent.rb") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/dependent-1.0.tar.gz"
      end
    end

    before do
      keg_tab(keg_path).write

      keg
      dependent_formula

      allow(Formula).to receive(:racks).and_return([rack])
      allow(Keg).to receive(:from_rack).with(rack).and_return(keg)
      allow(keg).to receive(:to_formula).and_return(dependent_formula)
    end

    it "uses formula dependencies without rereading the receipt", :aggregate_failures do
      allow(dependent_formula).to receive_messages(declared_runtime_dependencies:   [Dependency.new("testball")],
                                                   undeclared_runtime_dependencies: [])
      expect(dependent_formula).to receive(:runtime_dependencies).with(keg:).and_call_original

      expect(described_class.installed_dependent_names(["testball"])).to eq(["dependent"])
    end
  end

  context "with untrusted taps and receipts without a dependency list" do
    let!(:info) { tty_info("--verbose") }

    let!(:test_formula) { info_testball }

    before do
      keg_tab(HOMEBREW_CELLAR/"testball/0.1").write

      tap = Tap.fetch("thirdparty", "foo")
      write_test_file(tap.path/"Formula/untrusted.rb", <<~RUBY)
        class Untrusted < Formula
          url "https://brew.sh/untrusted-1.0.tar.gz"
        end
      RUBY

      untrusted_tab = keg_tab(HOMEBREW_CELLAR/"untrusted/1.0")
      untrusted_tab.tap = tap
      untrusted_tab.write

      stub_formula_info(info, test_formula)
    end

    after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"thirdparty" }

    it "skips those installed kegs", :trust_store do
      expect { info.info_formula(test_formula) }
        .to output(/^==> Installed Kegs and Versions$/).to_stdout
        .and not_to_output(/^Dependents/).to_stdout.and not_to_output.to_stderr
    end
  end

  context "when none are missing" do
    let!(:info) { tty_info }

    let(:test_formula) { info_testball(dependency: "bar") }

    before do
      direct_dependency = test_formula.deps.required.first

      tab = keg_tab(HOMEBREW_CELLAR/"testball/0.1")
      tab.runtime_dependencies = [{ "full_name" => "installed-dep", "version" => "1.0" }]
      tab.write

      keg_tab(HOMEBREW_CELLAR/"installed-dep/1.0").write

      allow(info).to receive(:github_info).with(test_formula).and_return("https://example.com/testball.rb")
      allow(test_formula).to receive_messages(core_formula?: false, missing_library_linkage: [[], Set.new],
                                              outdated?: false)
      allow(direct_dependency).to receive(:satisfied?).and_return(true)
    end

    it "summarises recursive runtime dependencies as all installed" do
      expect { info.info_formula(test_formula) }
        .to output(/Recursive Runtime \(1\): all installed .*✔/).to_stdout
        .and not_to_output(/missing/).to_stdout.and not_to_output.to_stderr
    end
  end

  context "when the formula is outdated" do
    let!(:info) { tty_info }

    let!(:test_formula) { info_testball(homepage: false) }

    before do
      write_runtime_tab(HOMEBREW_CELLAR/"testball/0.1", %w[installed-dep missing-dep dropped-dep].map do |name|
        { "full_name" => name, "version" => "1.0" }
      end)

      %w[installed-dep dropped-dep].each { (HOMEBREW_CELLAR/it/"1.0").mkpath }

      allow(info).to receive(:github_info).with(test_formula).and_return("https://example.com/testball.rb")
      allow(test_formula).to receive_messages(core_formula?: false, missing_library_linkage: [[], Set.new],
                                              outdated?: true)
      latest_runtime_deps = %w[installed-dep missing-dep new-dep].map { Dependency.new(it) }
      allow(test_formula).to receive(:runtime_dependencies).with(read_from_tab: false, undeclared: false)
                                                           .and_return(latest_runtime_deps)
    end

    it "counts recursive runtime dependencies of the latest version" do
      expect { info.info_formula(test_formula) }
        .to output(/Recursive Runtime \(3\): 1 installed .*✔.*, 2 not installed\n/).to_stdout
        .and not_to_output(/✘/).to_stdout.and not_to_output.to_stderr
    end
  end

  context "when the outdated keg's tab has none" do
    let!(:info) { tty_info }

    let!(:test_formula) { info_testball(homepage: false) }

    before do
      tab = keg_tab(HOMEBREW_CELLAR/"testball/0.1")
      tab.runtime_dependencies = []
      tab.write

      allow(info).to receive(:github_info).with(test_formula).and_return("https://example.com/testball.rb")
      allow(test_formula).to receive_messages(core_formula?: false, missing_library_linkage: [[], Set.new],
                                              outdated?: true)
      allow(test_formula).to receive(:runtime_dependencies).with(read_from_tab: false, undeclared: false)
                                                           .and_return([Dependency.new("new-dep")])
    end

    it "counts recursive runtime dependencies of the latest version" do
      expect { info.info_formula(test_formula) }
        .to output(/==> Dependencies\nRecursive Runtime \(1\): 0 installed .*✔.*, 1 not installed\n/).to_stdout
        .and not_to_output.to_stderr
    end
  end

  context "when those of the latest version cannot be determined" do
    let!(:info) { tty_info }

    let!(:test_formula) { info_testball(homepage: false) }

    before do
      tab = keg_tab(HOMEBREW_CELLAR/"testball/0.1")
      tab.runtime_dependencies = [{ "full_name" => "old-dep", "version" => "1.0" }]
      tab.write

      allow(info).to receive(:github_info).with(test_formula).and_return("https://example.com/testball.rb")
    end

    it "omits recursive runtime dependencies" do
      allow(test_formula).to receive_messages(core_formula?: false, missing_library_linkage: [[], Set.new],
                                              outdated?: true)
      allow(test_formula).to receive(:runtime_dependencies).with(read_from_tab: false,
                                                                 undeclared:    false).and_return([])

      expect do
        info.info_formula(test_formula)
      end.to not_to_output(/Recursive Runtime/).to_stdout.and not_to_output.to_stderr
    end
  end

  context "when there are no dependencies to show" do
    let!(:info) { tty_info }

    let!(:test_formula) { info_testball(homepage: false) }

    before do
      tab = keg_tab(HOMEBREW_CELLAR/"testball/0.1")
      tab.runtime_dependencies = [{ "full_name" => "old-dep", "version" => "1.0" }]
      tab.write

      allow(info).to receive(:github_info).with(test_formula).and_return("https://example.com/testball.rb")
      allow(test_formula).to receive_messages(core_formula?:           false,
                                              missing_library_linkage: [["libfoo.1.dylib"], Set.new],
                                              outdated?:               true)
      allow(test_formula).to receive(:runtime_dependencies).with(read_from_tab: false,
                                                                 undeclared:    false).and_return([])
    end

    it "lists missing libraries" do
      expect { info.info_formula(test_formula) }
        .to output(/==> Dependencies\nMissing libraries \(1\): .*libfoo\.1\.dylib/).to_stdout
        .and not_to_output.to_stderr
    end
  end

  context "with no installed rack as unsatisfied" do
    let!(:info) { tty_info }

    let!(:test_formula) { info_testball(homepage: false, dependency: "bar") }

    before do
      tab = keg_tab(HOMEBREW_CELLAR/"testball/0.1")
      tab.runtime_dependencies = [{ "full_name" => "bar", "version" => "1.0", "pkg_version" => "1.0" }]
      tab.write

      stub_formula_info(info, test_formula)
    end

    it "marks a tab-listed dep" do
      expect { info.info_formula(test_formula) }
        .to output(/Required \(1\): .*bar.*✘/).to_stdout
        .and not_to_output.to_stderr
    end
  end

  context "when the dep formula is not outdated" do
    let!(:info) { tty_info }

    let(:test_formula) { info_testball(homepage: false, dependency: "bar") }

    before do
      direct_dependency = test_formula.deps.required.first

      tab = keg_tab(HOMEBREW_CELLAR/"testball/0.1")
      tab.runtime_dependencies = [{ "full_name" => "bar", "version" => "1.0", "pkg_version" => "1.0" }]
      tab.write

      keg_tab(HOMEBREW_CELLAR/"bar/1.0").write

      bar_formula = instance_double(Formula, outdated?: false)
      allow(direct_dependency).to receive(:to_formula).and_return(bar_formula)

      allow(info).to receive(:github_info).with(test_formula).and_return("https://example.com/testball.rb")
      allow(test_formula).to receive_messages(core_formula?: false, missing_library_linkage: [[], Set.new],
                                              outdated?: false)
    end

    it "marks a tab-listed dep with an installed rack as satisfied" do
      expect { info.info_formula(test_formula) }
        .to output(/Required \(1\): .*bar.*✔/).to_stdout
        .and not_to_output.to_stderr
    end
  end

  context "when the dep formula is outdated" do
    let!(:info) { tty_info }

    let(:test_formula) { info_testball(homepage: false, dependency: "bar") }

    before do
      direct_dependency = test_formula.deps.required.first

      tab = keg_tab(HOMEBREW_CELLAR/"testball/0.1")
      tab.runtime_dependencies = [{ "full_name" => "bar", "version" => "1.0", "pkg_version" => "1.0" }]
      tab.write

      keg_tab(HOMEBREW_CELLAR/"bar/1.0").write

      bar_formula = instance_double(Formula, outdated?: true)
      allow(direct_dependency).to receive(:to_formula).and_return(bar_formula)

      allow(info).to receive(:github_info).with(test_formula).and_return("https://example.com/testball.rb")
      allow(test_formula).to receive_messages(core_formula?: false, missing_library_linkage: [[], Set.new],
                                              outdated?: false)
    end

    it "marks a tab-listed dep with an installed rack as outdated" do
      expect { info.info_formula(test_formula) }
        .to output(/Required \(1\): .*bar.*↑/).to_stdout
        .and not_to_output.to_stderr
    end
  end

  context "with an installed dependency of an uninstalled formula" do
    let!(:info) { tty_info }

    let(:test_formula) { info_testball(homepage: false, dependency: "bar") }

    before do
      direct_dependency = test_formula.deps.required.first

      keg_tab(HOMEBREW_CELLAR/"bar/1.0").write

      bar_formula = instance_double(Formula, outdated?: false)
      allow(direct_dependency).to receive(:to_formula).and_return(bar_formula)

      stub_formula_info(info, test_formula)
    end

    it "marks the dependency as satisfied" do
      expect { info.info_formula(test_formula) }
        .to output(/Required \(1\): .*bar.*✔/).to_stdout
        .and not_to_output.to_stderr
    end
  end

  context "with an outdated dependency of an uninstalled formula" do
    let!(:info) { tty_info }

    let(:test_formula) { info_testball(homepage: false, dependency: "bar") }

    before do
      direct_dependency = test_formula.deps.required.first

      keg_tab(HOMEBREW_CELLAR/"bar/1.0").write

      bar_formula = instance_double(Formula, outdated?: true)
      allow(direct_dependency).to receive(:to_formula).and_return(bar_formula)

      stub_formula_info(info, test_formula)
    end

    it "marks the dependency as upgradable" do
      expect { info.info_formula(test_formula) }
        .to output(/Required \(1\): .*bar.*↑/).to_stdout
        .and not_to_output.to_stderr
    end
  end

  context "when the underlying rack exists under a different name" do
    let!(:info) { tty_info }

    let(:test_formula) do
      formula("testball") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/testball-0.1.tar.gz"
        desc "Some test"

        depends_on "pkg-config"
      end
    end

    before do
      direct_dependency = test_formula.deps.required.first

      keg_tab(HOMEBREW_CELLAR/"pkgconf/2.5.1").write

      pkgconf_formula = instance_double(Formula, any_version_installed?: true, outdated?: false)
      allow(direct_dependency).to receive(:to_formula).and_return(pkgconf_formula)

      stub_formula_info(info, test_formula)
    end

    it "marks an aliased dep as installed" do
      expect { info.info_formula(test_formula) }
        .to output(/Required \(1\): .*pkg-config.*✔/).to_stdout
        .and not_to_output.to_stderr
    end
  end

  context "with a missing dependency of an uninstalled formula" do
    let!(:info) { tty_info }

    it "leaves the dependency unmarked" do
      formula = info_testball(homepage: false, dependency: "bar")

      stub_formula_info(info, formula)

      expect { info.info_formula(formula) }
        .to output(/Required \(1\): bar\n/).to_stdout
        .and not_to_output.to_stderr
    end
  end

  context "with an outdated formula and a dependency absent from its keg's tab" do
    let!(:info) { tty_info }

    let!(:test_formula) { info_testball(homepage: false, dependency: "bar") }

    before do
      tab = keg_tab(HOMEBREW_CELLAR/"testball/0.1")
      tab.runtime_dependencies = []
      tab.write

      allow(info).to receive(:github_info).with(test_formula).and_return("https://example.com/testball.rb")
      allow(test_formula).to receive_messages(core_formula?: false, missing_library_linkage: [[], Set.new],
                                              outdated?: true)
    end

    it "does not mark the dependency as unsatisfied" do
      expect { info.info_formula(test_formula) }
        .to output(/Required \(1\): bar\n/).to_stdout
        .and not_to_output.to_stderr
    end
  end

  context "when the formula is up to date" do
    let!(:info) { tty_info }

    let!(:test_formula) { info_testball(homepage: false, dependency: "bar") }

    before do
      tab = keg_tab(HOMEBREW_CELLAR/"testball/0.1")
      tab.runtime_dependencies = []
      tab.write

      allow(info).to receive(:github_info).with(test_formula).and_return("https://example.com/testball.rb")
      allow(test_formula).to receive_messages(core_formula?: false, missing_library_linkage: [[], Set.new],
                                              outdated?: false)
    end

    it "marks a dep absent from the installed keg's tab as unsatisfied" do
      expect { info.info_formula(test_formula) }
        .to output(/Required \(1\): .*bar.*✘/).to_stdout
        .and not_to_output.to_stderr
    end
  end

  context "with a red X" do
    let!(:info) { tty_info }

    let!(:test_formula) do
      formula("testball") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/testball-0.1.tar.gz"
        desc "Some test"

        depends_on "bar" => :recommended
        depends_on "baz" => :optional
      end
    end

    before do
      keg_tab(HOMEBREW_CELLAR/"testball/0.1").write

      allow(info).to receive(:github_info).with(test_formula).and_return("https://example.com/testball.rb")
      allow(test_formula).to receive_messages(core_formula?: false, missing_library_linkage: [[], Set.new],
                                              outdated?: false)
    end

    it "never marks a missing recommended or optional dependency" do
      expect { info.info_formula(test_formula) }
        .to output(/Recommended \(1\): bar\nOptional \(1\): baz\n/).to_stdout
        .and not_to_output(/✘/).to_stdout.and not_to_output.to_stderr
    end
  end

  context "when its rack exists" do
    let!(:info) { tty_info }

    let!(:test_formula) { info_testball(homepage: false, dependency: "bar") }

    before do
      tab = keg_tab(HOMEBREW_CELLAR/"testball/0.1")
      tab.runtime_dependencies = []
      tab.write

      keg_tab(HOMEBREW_CELLAR/"bar/1.0").write

      stub_formula_info(info, test_formula)
    end

    it "marks a dep absent from the installed keg's tab as installed" do
      expect { info.info_formula(test_formula) }
        .to output(/Required \(1\): .*bar.*↑/).to_stdout
        .and not_to_output.to_stderr
    end
  end

  context "when a formula would pour from a bottle" do
    let!(:info) { tty_info }

    let(:test_formula) do
      formula("testball") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/testball-0.1.tar.gz"
        homepage "https://brew.sh/testball"
        desc "Some test"

        depends_on "bar" => :build
      end
    end

    before do
      allow(info).to receive(:github_info).with(test_formula).and_return("https://example.com/testball.rb")
      allow(test_formula).to receive_messages(
        core_formula?:          false,
        recursive_dependencies: [],
        stable:                 instance_double(SoftwareSpec, version: Version.new("0.1"), bottled?: true),
        pour_bottle?:           true,
      )
    end

    it "omits build dependencies" do
      expect { info.info_formula(test_formula) }
        .to not_to_output(/Build \(1\): .*bar.*/).to_stdout
        .and not_to_output(/==> Dependencies/).to_stdout.and not_to_output.to_stderr
    end
  end

  context "when outdated" do
    let!(:info) { described_class.new([]) }

    let(:test_formula) do
      formula("testball") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/testball-0.1.tar.gz"
        homepage "https://brew.sh/testball"
        desc "Some test"
        revision 1
      end
    end

    before do
      allow(info).to receive(:github_info).with(test_formula).and_return("https://example.com/testball.rb")
      allow(test_formula).to receive_messages(core_formula?: false, outdated?: true)

      keg_tab(HOMEBREW_CELLAR/"testball/0.1").write
    end

    it "shows the installed and stable versions in the headline" do
      expect { info.info_formula(test_formula) }
        .to output(/\A==> testball: 0\.1 → stable 0\.1_1 \(Formula\)\n/).to_stdout
        .and not_to_output.to_stderr
    end
  end

  context "with Linux requirements" do
    let!(:info) { tty_info }

    let(:test_formula) { info_testball }

    it "prints them in the requirements section" do
      allow(info).to receive(:github_info).with(test_formula).and_return("https://example.com/testball.rb")
      allow(test_formula).to receive_messages(core_formula?: false,
                                              requirements:  Requirements.new(LinuxRequirement.new))

      expect { info.info_formula(test_formula) }
        .to output(/Requirements\nRequired: .*Linux/).to_stdout
        .and not_to_output(/supports Linux/).to_stdout.and not_to_output.to_stderr
    end
  end

  context "with an uninstalled formula and an unsatisfied architecture requirement" do
    let!(:info) { tty_info }

    let!(:test_formula) { info_testball }

    before do
      requirement = ArchRequirement.new([:arm64])
      allow(requirement).to receive(:satisfied?).and_return(false)
      allow(info).to receive(:github_info).with(test_formula).and_return("https://example.com/testball.rb")
      allow(test_formula).to receive_messages(core_formula?: false, requirements: Requirements.new(requirement))
    end

    it "marks the architecture requirement" do
      expect { info.info_formula(test_formula) }
        .to output(/Required: .*arm64 architecture.*✘/).to_stdout.and not_to_output.to_stderr
    end
  end

  context "with an uninstalled formula and an unsatisfied OS requirement" do
    let!(:info) { tty_info }

    let!(:test_formula) { info_testball }

    let!(:other_os_requirement) { OS.mac? ? LinuxRequirement.new : MacOSRequirement.new }

    it "marks the OS requirement" do
      other_os = OS.mac? ? "Linux" : "macOS"
      allow(info).to receive(:github_info).with(test_formula).and_return("https://example.com/testball.rb")
      allow(test_formula).to receive_messages(core_formula?: false,
                                              requirements:  Requirements.new(other_os_requirement))

      expect { info.info_formula(test_formula) }
        .to output(/Required: .*#{other_os}.*✘/).to_stdout.and not_to_output.to_stderr
    end
  end

  context "with a satisfied requirement on an uninstalled formula" do
    let!(:info) { tty_info }

    let!(:test_formula) { info_testball }

    before do
      requirement = ArchRequirement.new([:arm64])
      allow(requirement).to receive(:satisfied?).and_return(true)
      allow(info).to receive(:github_info).with(test_formula).and_return("https://example.com/testball.rb")
      allow(test_formula).to receive_messages(core_formula?: false, requirements: Requirements.new(requirement))
    end

    it "keeps the requirement marked" do
      expect { info.info_formula(test_formula) }
        .to output(/Required: .*arm64 architecture.*✔/).to_stdout.and not_to_output.to_stderr
    end
  end

  context "for formulae that only run on another OS" do
    let!(:info) { tty_info }

    let!(:test_formula) { info_testball }

    it "hides source install metadata" do
      os_requirement = OS.mac? ? LinuxRequirement.new : MacOSRequirement.new([:sonoma])
      allow(info).to receive(:github_info).with(test_formula).and_return("https://example.com/testball.rb")
      allow(test_formula).to receive_messages(core_formula?: false, requirements: Requirements.new(os_requirement))

      expect { info.info_formula(test_formula) }
        .to not_to_output(/Installs from source: yes/).to_stdout.and not_to_output.to_stderr
    end
  end

  context "for incompatible formulae" do
    let!(:info) { tty_info }

    it "hides source install metadata" do
      formula = info_testball
      allow(info).to receive(:github_info).with(formula).and_return("https://example.com/testball.rb")
      allow(formula).to receive_messages(core_formula?: false, incompatible?: true)

      expect { info.info_formula(formula) }
        .to not_to_output(/Installs from source: yes/).to_stdout.and not_to_output.to_stderr
    end
  end

  context "for formulae that can't be installed on this platform" do
    let!(:info) { tty_info }

    it "hides source install metadata" do
      formula = info_testball
      allow(info).to receive(:github_info).with(formula).and_return("https://example.com/testball.rb")
      allow(formula).to receive_messages(core_formula?: false, valid_platform?: false)

      expect { info.info_formula(formula) }
        .to not_to_output(/Installs from source: yes/).to_stdout.and not_to_output.to_stderr
    end
  end

  context "for disabled formulae" do
    let!(:info) { tty_info }

    let(:test_formula) do
      formula("testball") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/testball-0.1.tar.gz"
        homepage "https://brew.sh/testball"
        desc "Some test"
        disable! date: "2024-01-01", because: :unmaintained
      end
    end

    it "hides source install metadata" do
      allow(info).to receive(:github_info).with(test_formula).and_return("https://example.com/testball.rb")
      allow(test_formula).to receive(:core_formula?).and_return(false)

      expect { info.info_formula(test_formula) }
        .to not_to_output(/Installs from source: yes/).to_stdout.and not_to_output.to_stderr
    end
  end

  context "with --verbose and executables in bin and sbin" do
    let!(:info) { described_class.new(["--verbose"]) }

    let!(:test_formula) { info_testball }

    before do
      keg_path = HOMEBREW_CELLAR/"testball/0.1"
      (keg_path/"bin").mkpath
      (keg_path/"sbin").mkpath
      ["bin/testball", "bin/another", "sbin/daemon"].each do |rel|
        file = keg_path/rel
        file.write("#!/bin/sh\n")
        file.chmod(0755)
      end
      keg_tab(keg_path).write

      stub_formula_info(info, test_formula)
    end

    it "lists both directories in the Binaries section" do
      expect { info.info_formula(test_formula) }
        .to output(a_string_including("==> Binaries\nanother\ndaemon\ntestball\n")).to_stdout
        .and not_to_output.to_stderr
    end
  end

  describe "shadowed executables" do
    let(:testball) do
      formula("testball", url: "https://brew.sh/testball-0.1.tar.gz")
    end
    let(:shadowed_text) do
      "Your shell uses these commands from /usr/local/bin instead of testball's:\ntestball\n"
    end

    before do
      keg_path = HOMEBREW_CELLAR/"testball/0.1"
      (keg_path/"bin").mkpath
      %w[testball another].each do |name|
        file = keg_path/"bin"/name
        file.write("#!/bin/sh\n")
        file.chmod(0755)
      end
      tab = Tab.empty
      tab.tabfile = keg_path/AbstractTab::FILENAME
      tab.write
      testball.opt_prefix.parent.mkpath
      FileUtils.ln_s(keg_path, testball.opt_prefix)

      shadower = Pathname.new("/usr/local/bin/testball")
      allow(shadower).to receive(:realpath).and_return(shadower)
      allow_any_instance_of(Object).to receive(:which).and_call_original
      allow_any_instance_of(Object).to receive(:which).with("testball", ORIGINAL_PATHS).and_return(shadower)
      allow(testball).to receive_messages(core_formula?: false, missing_library_linkage: [[], Set.new])
    end

    it "lists them in the Caveats without --verbose" do
      info = described_class.new([])
      allow(info).to receive(:github_info).with(testball).and_return("https://example.com/testball.rb")

      expect { info.info_formula(testball) }
        .to output(a_string_including("==> Caveats\n#{shadowed_text}")).to_stdout
        .and not_to_output.to_stderr
    end

    it "moves them from the Caveats into the Binaries section with --verbose" do
      info = described_class.new(["--verbose"])
      allow(info).to receive(:github_info).with(testball).and_return("https://example.com/testball.rb")

      expect { info.info_formula(testball) }
        .to output(a_string_including("==> Binaries\nanother\n\n#{shadowed_text}")).to_stdout
        .and not_to_output(/==> Caveats/).to_stdout
        .and not_to_output.to_stderr
    end
  end

  context "when the formula is not installed with --verbose" do
    let!(:info) { described_class.new(["--verbose"]) }

    let!(:test_formula) { info_testball }

    before do
      bottle = instance_double(
        Bottle,
        path_exec_files: ["bin/testball", "bin/another", "sbin/daemon"],
        bottle_size:     nil,
        installed_size:  nil,
      )
      allow(bottle).to receive(:fetch_tab)
      allow(test_formula).to receive_messages(bottle:, core_formula?: false)
      allow(info).to receive(:github_info).with(test_formula).and_return("https://example.com/testball.rb")
    end

    it "prints a Binaries section from the bottle manifest" do
      expect { info.info_formula(test_formula) }
        .to output(a_string_including("==> Binaries\nanother\ndaemon\ntestball\n")).to_stdout
        .and not_to_output.to_stderr
    end
  end

  context "without --verbose" do
    let!(:info) { described_class.new([]) }

    let!(:test_formula) { info_testball }

    before do
      keg_path = HOMEBREW_CELLAR/"testball/0.1"
      (keg_path/"bin").mkpath
      binary = keg_path/"bin/testball"
      binary.write("#!/bin/sh\n")
      binary.chmod(0755)
      tab = Tab.empty
      tab.tabfile = keg_path/AbstractTab::FILENAME
      tab.write

      stub_formula_info(info, test_formula)
    end

    it "omits the Binaries section" do
      expect do
        info.info_formula(test_formula)
      end.to not_to_output(/==> Binaries/).to_stdout.and not_to_output.to_stderr
    end
  end

  context "when no executables are installed" do
    let!(:info) { described_class.new(["--verbose"]) }

    let!(:test_formula) { info_testball }

    before do
      keg_path = HOMEBREW_CELLAR/"testball/0.1"
      (keg_path/"lib").mkpath
      tab = Tab.empty
      tab.tabfile = keg_path/AbstractTab::FILENAME
      tab.write

      stub_formula_info(info, test_formula)
    end

    it "omits the Binaries section" do
      expect do
        info.info_formula(test_formula)
      end.to not_to_output(/==> Binaries/).to_stdout.and not_to_output.to_stderr
    end
  end

  describe "::installation_status" do
    it "prints on-request installs explicitly" do
      expect(Utils::InfoDisplay.installation_status(instance_double(Tab, installed_on_request: true)))
        .to eq("Installed (on request)")
    end

    it "treats non-requested installs as dependency installs" do
      expect(Utils::InfoDisplay.installation_status(instance_double(Tab, installed_on_request: false)))
        .to eq("Installed (as dependency)")
    end
  end

  describe "::metadata_lines" do
    before { allow($stdout).to receive(:tty?).and_return(true) }

    context "for pinned formulae" do
      let(:test_formula) { formula("testball", url: "https://brew.sh/testball-1.0") }

      let(:pin_time) { Time.at(1_720_189_900) }

      before do
        allow(test_formula).to receive_messages(any_version_installed?: true, pinned?: true, pinned_version: "1.0")

        dir = mktmpdir
        pin_path = Pathname(dir/"testball")
        pin_path.write("pin")

        File.utime(pin_time, pin_time, pin_path.to_s)
        allow(FormulaPin).to receive(:new).with(test_formula).and_return(instance_double(FormulaPin, path: pin_path))
      end

      it "returns summary lines" do
        expect(Utils::InfoDisplay.metadata_lines(test_formula, installed: true)).to eq([
          "Pinned: 1.0 on #{pin_time.strftime("%Y-%m-%d at %H:%M:%S")}",
        ])
      end
    end

    context "with pinned casks" do
      let(:cask) do
        Cask::Cask.new("test-cask") do
          version "1.0"
          url "https://brew.sh/test-cask.zip"
        end
      end

      let(:pin_time) { Time.at(1_720_189_900) }

      before do
        allow(cask).to receive_messages(pinned?: true, pinned_version: "1.0")

        dir = mktmpdir
        pin_path = Pathname(dir/"test-cask")
        pin_path.write("pin")

        File.utime(pin_time, pin_time, pin_path.to_s)
        allow(cask).to receive(:pin_path).and_return(pin_path)
      end

      it "returns summary lines" do
        expect(Utils::InfoDisplay.metadata_lines(cask, installed: true)).to eq([
          "Pinned: 1.0 on #{pin_time.strftime("%Y-%m-%d at %H:%M:%S")}",
        ])
      end
    end
  end

  describe "::github_remote_path" do
    let(:remote) { "https://github.com/Homebrew/homebrew-core" }

    specify "returns correct URLs", :aggregate_failures do
      expect(described_class.new([]).github_remote_path(remote, "Formula/git.rb"))
        .to eq("https://github.com/Homebrew/homebrew-core/blob/HEAD/Formula/git.rb")

      expect(described_class.new([]).github_remote_path("#{remote}.git", "Formula/git.rb"))
        .to eq("https://github.com/Homebrew/homebrew-core/blob/HEAD/Formula/git.rb")

      expect(described_class.new([]).github_remote_path("git@github.com:user/repo", "foo.rb"))
        .to eq("https://github.com/user/repo/blob/HEAD/foo.rb")

      expect(described_class.new([]).github_remote_path("https://mywebsite.com", "foo/bar.rb"))
        .to eq("https://mywebsite.com/foo/bar.rb")
    end
  end

  describe "Aliases and Old Names rows" do
    it "lists aliases on their own row when the formula has any" do
      info = described_class.new([])
      main_formula = formula("testball", url: "https://brew.sh/testball-1.0.tar.gz")
      allow(main_formula).to receive_messages(aliases: ["testball@1.0", "tball", "googleball"], oldnames: [])
      allow(info).to receive(:github_info).with(main_formula).and_return("https://example.com/testball.rb")

      expect { info.info_formula(main_formula) }
        .to output(/^Aliases: testball@1\.0, tball, googleball$/).to_stdout
        .and not_to_output(/^Old Names:/).to_stdout
        .and not_to_output.to_stderr
    end

    it "renders aliases and old names on separate rows when both exist" do
      info = described_class.new([])
      main_formula = formula("testball", url: "https://brew.sh/testball-1.0.tar.gz")
      allow(main_formula).to receive_messages(aliases: ["testball@1.0", "tball"], oldnames: ["foo", "bar"])
      allow(info).to receive(:github_info).with(main_formula).and_return("https://example.com/testball.rb")

      expect { info.info_formula(main_formula) }
        .to output(/^Aliases: testball@1\.0, tball\nOld Names: foo, bar$/).to_stdout
        .and not_to_output.to_stderr
    end

    it "renders only an Old Names row when there are no aliases" do
      info = described_class.new([])
      main_formula = formula("testball", url: "https://brew.sh/testball-1.0.tar.gz")
      allow(main_formula).to receive_messages(aliases: [], oldnames: ["foo"])
      allow(info).to receive(:github_info).with(main_formula).and_return("https://example.com/testball.rb")

      expect { info.info_formula(main_formula) }
        .to output(/^Old Names: foo$/).to_stdout
        .and not_to_output(/^Aliases:/).to_stdout
        .and not_to_output.to_stderr
    end

    it "omits both rows when there are none" do
      info = described_class.new([])
      main_formula = formula("testball", url: "https://brew.sh/testball-1.0.tar.gz")
      allow(main_formula).to receive_messages(aliases: [], oldnames: [])
      allow(info).to receive(:github_info).with(main_formula).and_return("https://example.com/testball.rb")

      expect { info.info_formula(main_formula) }
        .to not_to_output(/^Aliases:/).to_stdout
        .and not_to_output(/^Old Names:/).to_stdout
        .and not_to_output.to_stderr
    end
  end

  describe "Installed section" do
    let(:versioned) do
      keg_tab(HOMEBREW_CELLAR/"testball@0.9/0.9").write
      formula("testball@0.9", url: "https://brew.sh/testball-0.9.tar.gz") do
        T.bind(self, T.class_of(Formula))
        keg_only :versioned_formula
      end
    end

    context "with installed sibling versions" do
      let!(:info) { described_class.new([]) }

      let!(:main_formula) { formula("testball", url: "https://brew.sh/testball-1.0.tar.gz") }

      before do
        main_keg = HOMEBREW_CELLAR/"testball/1.0"
        keg_tab(main_keg).write
        (HOMEBREW_LINKED_KEGS/"testball").parent.mkpath
        FileUtils.ln_s(main_keg, HOMEBREW_LINKED_KEGS/"testball")

        allow(main_formula).to receive_messages(versioned_formulae: [versioned], outdated?: false)
        allow(versioned).to receive(:outdated?).and_return(false)
        allow(info).to receive(:github_info).with(main_formula).and_return("https://example.com/testball.rb")
        allow_any_instance_of(Keg).to receive(:abv).and_return("1 file, 1KB")
      end

      it "lists the formula alongside its versioned siblings" do
        expect { info.info_formula(main_formula) }
          .to output(<<~EOS).to_stdout
            ==> testball: stable 1.0 (Formula)
            Installed (as dependency)
            From: https://example.com/testball.rb
            ==> Installed Versions
            testball     1.0 (1 file, 1KB) [Linked]
            testball@0.9 0.9 (1 file, 1KB)
          EOS
                            .and not_to_output.to_stderr
      end
    end

    context "with multiple installed versions of an outdated formula" do
      let!(:info) { described_class.new([]) }

      let!(:main_formula) do
        formula("testball") do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/testball-2.0.tar.gz"
          version "2.0"
        end
      end

      before do
        ["1.0", "0.9"].each { |version| keg_tab(HOMEBREW_CELLAR/"testball/#{version}").write }

        allow(main_formula).to receive_messages(versioned_formulae: [], outdated?: true)
        allow(info).to receive(:github_info).with(main_formula).and_return("https://example.com/testball.rb")
        allow_any_instance_of(Keg).to receive(:abv).and_return("1 file, 1KB")
      end

      it "shows installed → latest only on the newest keg" do
        expect { info.info_formula(main_formula) }
          .to output(<<~EOS).to_stdout
            ==> testball: 1.0 → stable 2.0 (Formula)
            Installed (as dependency)
            From: https://example.com/testball.rb
            ==> Installed Versions
            testball 1.0 → 2.0 (1 file, 1KB)
          EOS
                            .and not_to_output.to_stderr
      end
    end

    context "with older unlinked kegs" do
      let!(:info) { described_class.new([]) }

      let!(:main_formula) { formula("testball", url: "https://brew.sh/testball-1.0.tar.gz") }

      before do
        ["1.0", "0.9"].each do |version|
          keg_path = HOMEBREW_CELLAR/"testball/#{version}"
          keg_tab(keg_path).write
        end

        allow(main_formula).to receive(:versioned_formulae).and_return([])
        allow(info).to receive(:github_info).with(main_formula).and_return("https://example.com/testball.rb")
      end

      it "hides them by default" do
        expect { info.info_formula(main_formula) }
          .to output(/==> Installed Versions\n.*testball\b.*\s+1\.0\s+\(/).to_stdout
          .and not_to_output(/\s+0\.9\s+\(/).to_stdout
          .and not_to_output.to_stderr
      end
    end

    context "with an installed unversioned parent" do
      let(:info) { described_class.new([]) }

      let(:versions) do
        Regexp.new(
          "==> Installed Versions\n" \
          ".*testball\\b.*\\s+1\\.0\\s+\\(.*\\)\n" \
          ".*testball@0\\.9\\b.*\\s+0\\.9\\s+\\(",
        )
      end

      before do
        parent = formula("testball", url: "https://brew.sh/testball-1.0.tar.gz")

        parent_keg = HOMEBREW_CELLAR/"testball/1.0"
        (parent_keg/"bin").mkpath
        keg_tab(parent_keg).write

        allow(versioned).to receive(:versioned_formulae).and_return([])
        allow(Formulary).to receive(:factory).with("testball").and_return(parent)
        allow(info).to receive(:github_info).with(versioned).and_return("https://example.com/testball.rb")
      end

      it "includes both installed versions" do
        expect { info.info_formula(versioned) }.to output(versions).to_stdout.and not_to_output.to_stderr
      end
    end

    context "when only the current formula is installed" do
      let!(:info) { described_class.new([]) }

      let!(:main_formula) { formula("testball", url: "https://brew.sh/testball-1.0.tar.gz") }

      before do
        keg_path = HOMEBREW_CELLAR/"testball/1.0"
        keg_tab(keg_path).write

        allow(main_formula).to receive(:versioned_formulae).and_return([])
        allow(info).to receive(:github_info).with(main_formula).and_return("https://example.com/testball.rb")
      end

      it "renders the section even" do
        expect { info.info_formula(main_formula) }
          .to output(/==> Installed Versions\n.*testball\b.*\s+1\.0\s+\(/).to_stdout
          .and not_to_output.to_stderr
      end
    end

    context "when the queried formula is uninstalled but a sibling is installed" do
      let!(:info) { described_class.new([]) }

      let!(:test_versioned) do
        formula("testball@0.9") do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/testball-0.9.tar.gz"
          keg_only :versioned_formula
        end
      end

      before do
        parent = formula("testball", url: "https://brew.sh/testball-1.0.tar.gz")

        keg_tab(HOMEBREW_CELLAR/"testball/1.0").write

        allow(test_versioned).to receive(:versioned_formulae).and_return([])
        allow(Formulary).to receive(:factory).with("testball").and_return(parent)
        allow(info).to receive(:github_info).with(test_versioned).and_return("https://example.com/testball.rb")
      end

      it "renders the section" do
        expect { info.info_formula(test_versioned) }
          .to output(/==> Installed Versions\n.*testball\b.*\s+1\.0\s+\(/).to_stdout
          .and not_to_output(/testball@0\.9 \(0\.9\)/).to_stdout
          .and not_to_output.to_stderr
      end
    end

    context "with --verbose" do
      let!(:info) { described_class.new(["--verbose"]) }

      let!(:main_formula) { formula("testball", url: "https://brew.sh/testball-1.0.tar.gz") }

      before do
        ["0.9", "1.0", "0.10"].each { |version| keg_tab(HOMEBREW_CELLAR/"testball/#{version}").write }

        allow(main_formula).to receive_messages(versioned_formulae: [], outdated?: false)
        allow(info).to receive(:github_info).with(main_formula).and_return("https://example.com/testball.rb")
        allow_any_instance_of(Keg).to receive(:abv).and_return("1 file, 1KB")
      end

      it "lists every installed keg of a formula, newest first," do
        expect { info.info_formula(main_formula) }
          .to output(<<~EOS).to_stdout
            ==> testball: stable 1.0 (Formula)
            Installed (as dependency)
            From: https://example.com/testball.rb
            ==> Installed Kegs and Versions
            testball 1.0  (1 file, 1KB)
              Cellar: #{HOMEBREW_CELLAR}/testball/1.0
              Built from source
            testball 0.10 (1 file, 1KB)
              Cellar: #{HOMEBREW_CELLAR}/testball/0.10
              Built from source
            testball 0.9  (1 file, 1KB)
              Cellar: #{HOMEBREW_CELLAR}/testball/0.9
              Built from source
          EOS
                            .and not_to_output.to_stderr
      end
    end

    context "when nothing in the family is installed" do
      let!(:info) { described_class.new([]) }

      let(:main_formula) { formula("testball", url: "https://brew.sh/testball-1.0.tar.gz") }

      it "omits the section" do
        allow(main_formula).to receive(:versioned_formulae).and_return([])
        allow(info).to receive(:github_info).with(main_formula).and_return("https://example.com/testball.rb")

        expect { info.info_formula(main_formula) }
          .to not_to_output(/==> Installed Versions\b/).to_stdout
          .and not_to_output.to_stderr
      end
    end
  end

  describe "#github_info" do
    let(:tap) { CoreTap.instance }

    let(:formula_path) { tap.formula_dir/"t/testball.rb" }

    it "returns the local path for an installed cask whose file lives outside its tap" do
      cask_tap = CoreCaskTap.instance
      cask_path = Cask::Caskroom.path/"removed-cask/.metadata/1.0/20250101000000.000/Casks/removed-cask.rb"
      cask = Cask::Cask.new("removed-cask", tap: cask_tap, sourcefile_path: cask_path)
      allow(cask_tap).to receive(:remote).and_return(cask_tap.default_remote)

      expect(described_class.new([]).github_info(cask)).to eq(cask_path.to_s)
    end

    it "links to a cask's file in its tap", :cask do
      allow(CoreCaskTap.instance).to receive(:remote).and_return(CoreCaskTap.instance.default_remote)

      expect(described_class.new([]).github_info(Cask::CaskLoader.load("local-caffeine")))
        .to eq("https://github.com/Homebrew/homebrew-cask/blob/HEAD/Casks/local-caffeine.rb")
    end

    it "links to where a cask without a Ruby source file lives in its tap" do
      cask = Cask::Cask.new("local-caffeine", tap: CoreCaskTap.instance)

      expect(described_class.new([]).github_info(cask))
        .to eq("https://github.com/Homebrew/homebrew-cask/blob/HEAD/Casks/l/local-caffeine.rb")
    end

    it "returns the local path for a formula whose file lives outside its tap" do
      # Simulates a formula that was removed from its tap but is still installed,
      # so it gets loaded from the keg's `.brew/` directory by `FromKegLoader`.
      keg_formula_path = HOMEBREW_CELLAR/"testball/0.1/.brew/testball.rb"
      formula_instance = formula("testball", path: keg_formula_path, tap:, url: "https://brew.sh/testball-0.1.tar.gz")

      expect(described_class.new([]).github_info(formula_instance))
        .to eq(keg_formula_path.to_s)
    end

    context "for a formula whose file lives inside its tap" do
      let!(:formula_path) { write_test_file(tap.new_formula_path("testball"), "") }

      before do
        system "git", "-C", tap.path, "init", "--quiet"
        system "git", "-C", tap.path, "remote", "add", "origin", tap.default_remote
        system "git", "-C", tap.path, "add", formula_path.to_s
      end

      it "returns a GitHub URL" do
        formula_instance = formula("testball", path: formula_path, tap:, url: "https://brew.sh/testball-0.1.tar.gz")

        expect(described_class.new([]).github_info(formula_instance))
          .to eq("https://github.com/Homebrew/homebrew-core/blob/HEAD/" \
                 "#{formula_path.relative_path_from(tap.path)}")
      end
    end

    context "with an API formula and no local tap" do
      let(:formula_instance) do
        formula("testball", path: tap.new_formula_path("testball"), tap:) do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/testball-0.1.tar.gz"
        end
      end

      before do
        allow(formula_instance).to receive(:loaded_from_api?).and_return(true)
        allow(Utils).to receive(:popen_read).and_raise("Git should not be spawned for API formulae")
        allow(SystemCommand).to receive(:quiet_system).and_raise("Git should not be spawned for API formulae")
      end

      it "returns a GitHub URL" do
        expect(described_class.new([]).github_info(formula_instance))
          .to eq("https://github.com/Homebrew/homebrew-core/blob/HEAD/" \
                 "#{formula_instance.path.relative_path_from(tap.path)}")
      end
    end

    def setup_untracked_formula
      formula_path.dirname.mkpath
      formula_path.write <<~RUBY
        class Testball < Formula
          url "https://brew.sh/testball-0.1.tar.gz"
        end
      RUBY
      system "git", "-C", tap.path, "init", "--quiet"
      system "git", "-C", tap.path, "remote", "add", "origin", tap.default_remote
    end

    context "when a local formula is untracked" do
      before { setup_untracked_formula }

      it "returns the local path when the formula is not installed" do
        expect(described_class.new([]).github_info(Formulary.from_path(formula_path)))
          .to eq(formula_path.to_s)
      end
    end

    test_each(["homebrew/foo", nil]) do |installed_tap|
      context "when the installed tap is #{installed_tap.inspect}" do
        before do
          setup_untracked_formula
          ENV["HOMEBREW_NO_INSTALL_FROM_API"] = "1"
          keg_path = HOMEBREW_CELLAR/"testball/0.1"
          (keg_path/".brew").mkpath
          (keg_path/".brew/testball.rb").write(formula_path.read)
          (keg_path/AbstractTab::FILENAME).write({ source: { tap: installed_tap } }.to_json)
          (HOMEBREW_PREFIX/"opt/testball").make_relative_symlink(keg_path)
        end

        it "returns the selected formula's path" do
          expect(described_class.new(["homebrew/core/testball"])
                                .github_info(Formulary.factory("homebrew/core/testball")))
            .to eq(formula_path.to_s)
        end
      end
    end

    context "when a local formula is untracked with and without the API" do
      before do
        setup_untracked_formula

        (keg_path/".brew").mkpath
        (keg_path/".brew/testball.rb").write(formula_path.read)
        (keg_path/AbstractTab::FILENAME).write({ source: { tap: tap.name } }.to_json)
        (HOMEBREW_PREFIX/"opt/testball").make_relative_symlink(keg_path)
        allow(Homebrew::API).to receive_messages(formula_names: [], formula_aliases: {}, formula_renames: {},
                                                 formula_tap_migrations: {}, formula_name?: false)
      end

      let(:keg_path) { HOMEBREW_CELLAR/"testball/0.1" }

      test_each([nil, "1"]) do |no_api|
        it "identifies the installed file with HOMEBREW_NO_INSTALL_FROM_API=#{no_api.inspect}" do
          ENV["HOMEBREW_NO_INSTALL_FROM_API"] = no_api
          tap.clear_cache
          formula = Formulary.from_keg(Keg.new(keg_path))
          expect(Pathname(described_class.new([]).github_info(formula)).realpath).to eq(keg_path/".brew/testball.rb")
        end
      end
    end

    context "when a local formula is untracked with multiple formulae in a tap" do
      before do
        setup_untracked_formula

        (formula_path.dirname/"testball2.rb").write(formula_path.read.sub("Testball", "Testball2"))
        info
        allow(Utils).to receive(:popen_read).and_call_original
      end

      let(:command_output) do
        receive(:popen_read).with(Utils::Git.git, "-C", tap.path, "ls-files", "-z")
                            .once
                            .and_call_original
      end

      let(:info) { described_class.new([]) }

      it "queries the index once" do
        expect(Utils).to command_output

        %w[testball testball2].each do |name|
          info.github_info(Formulary.from_path(formula_path.dirname/"#{name}.rb"))
        end
      end
    end
  end

  it "lists executable names from an uninstalled formula's bottle" do
    f = formula("testball", url: "https://brew.sh/test-1.0.tar.gz")
    allow(f).to receive(:bottle).and_return(instance_double(Bottle, path_exec_files: ["bin/testball"]))
    expect(described_class.new(["testball"]).formula_binaries(f, [])).to eq(["testball"])
  end

  def info_for(packages, *args)
    info = described_class.new(args)
    allow(info.args.named).to receive(:to_formulae_and_casks_and_unavailable).and_return(packages)
    info
  end

  describe "--analytics" do
    it "prints global analytics without named arguments" do
      info = described_class.new(["--analytics"])

      expect(Utils::Analytics).to receive(:output).with(args: info.args)

      info.run
    end

    it "prints analytics for core packages and searches for unavailable names", :aggregate_failures, :cask do
      formula = info_testball
      cask = Cask::CaskLoader.load("local-caffeine")
      info = info_for([formula, cask, FormulaOrCaskUnavailableError.new("missing")],
                      "--analytics", "testball", "local-caffeine", "missing")

      expect(Utils::Analytics).to receive(:formula_output).with(formula, args: info.args)
      expect(Utils::Analytics).to receive(:cask_output).with(cask, args: info.args)
      expect(Utils::Analytics).to receive(:output).with(filter: "missing", args: info.args)

      info.run
    end

    it "does not look up analytics for formulae outside homebrew/core" do
      tapped = formula("tapped", tap: Tap.fetch("user/repo"), url: "https://brew.sh/tapped-1.0")

      expect(Utils::Analytics).not_to receive(:formula_output)

      info_for([tapped], "--analytics", "tapped").run
    end

    it "rejects an unsupported number of days" do
      expect { described_class.new(["--analytics", "--days=7"]).run }
        .to raise_error(UsageError, /`--days` must be one of 30, 90, 365\./)
    end

    it "rejects categories that do not apply to named formulae" do
      expect { described_class.new(["--analytics", "--category=cask-install", "testball"]).run }.to raise_error(
        UsageError, /`--category` must be one of install, install-on-request, build-error when querying formulae\./
      )
    end

    it "rejects unknown categories" do
      expect { described_class.new(["--analytics", "--category=downloads"]).run }.to raise_error(
        UsageError, /`--category` must be one of install, install-on-request, build-error, cask-install, os-version\./
      )
    end
  end

  describe "--github" do
    it "requires a formula or cask" do
      expect { described_class.new(["--github"]).run }.to raise_error(FormulaOrCaskUnspecifiedError)
    end

    it "opens the source of each named package in a browser" do
      formula = info_testball

      expect(Utils::Browser).to receive(:open).with(formula.path.to_s)

      info_for([formula], "--github", "testball").run
    end
  end

  it "prints the number of installed kegs and their total size without arguments" do
    %w[foo bar].each { |name| write_test_file(HOMEBREW_CELLAR/name/"1.0/file", "") }

    expect { described_class.new([]).run }.to output(/\A2 kegs, 2 files, \S+\n\z/).to_stdout
  end

  it "lists installed formulae from largest to smallest with --sizes" do
    formulae = %w[empty large].map { |name| formula(name, url: "https://brew.sh/#{name}-1.0") }
    formulae.each { |formula| formula.prefix.mkpath }
    (HOMEBREW_CELLAR/"large/1.0/data").write("data" * 4096)
    allow(Formula).to receive(:installed).and_return(formulae)

    expect { described_class.new(["--sizes"]).run }
      .to output(/\A==> Formulae sizes:\nlarge +\S+\nempty +\S+\nTotal +\S+\n\z/).to_stdout
  end

  describe "--json" do
    it "prints every available formula without named arguments" do
      allow(Formula).to receive(:all).and_return([formula("available", url: "https://brew.sh/available-1.0")])

      expect { described_class.new(["--json=v1"]).run }.to output(/"name": "available"/).to_stdout
    end

    it "prints installed formulae with --installed" do
      allow(Formula).to receive(:installed).and_return([formula("installed", url: "https://brew.sh/installed-1.0")])

      expect { described_class.new(["--json=v1", "--installed"]).run }.to output(/"name": "installed"/).to_stdout
    end

    context "with casks only", :cask do
      let(:cask) { Cask::CaskLoader.load("local-caffeine") }
      let(:only_cask) do
        satisfy do |json|
          formulae, casks = JSON.parse(json).fetch_values("formulae", "casks")
          formulae.empty? && casks.map { |cask| cask["token"] } == ["local-caffeine"]
        end
      end

      it "prints every available cask" do
        allow(Cask::Cask).to receive(:all).and_return([cask])
        allow(Formula).to receive(:all).and_return([])

        expect { described_class.new(["--json=v2"]).run }.to output(only_cask).to_stdout
      end

      it "prints installed casks with --installed" do
        allow(Cask::Caskroom).to receive(:casks).and_return([cask])

        expect { described_class.new(["--json=v2", "--cask", "--installed"]).run }.to output(only_cask).to_stdout
      end
    end

    test_each(["v1", "v2"]) do |version|
      it "includes each formula's variations with --json=#{version} --variations" do
        expect { info_for([info_testball], "--json=#{version}", "--variations", "testball").run }
          .to output(/"variations": \{\}/).to_stdout
      end
    end
  end

  it "explains why an unavailable formula is missing" do
    info = info_for([FormulaOrCaskUnavailableError.new("pip")], "pip")

    expect { info.print_info }.to output(/pip is part of the python formula:/).to_stderr
  end

  it "fails for a formula whose keg cannot be found" do
    expect { info_for([NoSuchKegError.new("testball")], "testball").run }.to raise_error(NoSuchKegError)
  end

  it "fails for packages it cannot describe" do
    keg = Keg.new((HOMEBREW_CELLAR/"testball/0.1").tap(&:mkpath))

    expect { info_for([keg], "testball").run }.to raise_error(TypeError, "Unexpected package for testball")
  end

  describe "#formula_installation_status" do
    let(:bottle) { instance_double(Bottle, bottle_size: 2000, installed_size: 5000) }
    let(:installation_status) do
      formula = info_testball
      allow(formula).to receive(:bottle).and_return(bottle)
      described_class.new([]).formula_installation_status(formula, installed: false, verbose: false)
    end

    it "reports the bottle and installed sizes of an uninstalled formula" do
      expect(installation_status).to eq(["Not installed", "Bottle Size: 2KB", "Installed Size: 5KB"])
    end

    it "omits the sizes when the bottle's manifest cannot be read" do
      allow(bottle).to receive(:bottle_size).and_raise("manifest unavailable")

      expect(installation_status).to eq(["Not installed"])
    end
  end

  it "shows the options a dependency is required with" do
    info = tty_info
    formula = info_testball(dependency: { "bar" => "with-foo" })
    stub_formula_info(info, formula)

    expect { info.info_formula(formula) }.to output(/Required \(1\): bar --with-foo\n/).to_stdout
  end
end
