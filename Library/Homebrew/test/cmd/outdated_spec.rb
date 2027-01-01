# typed: true
# frozen_string_literal: true

require "cmd/outdated"
require "cmd/shared_examples/args_parse"

RSpec.describe Homebrew::Cmd::Outdated do
  it_behaves_like "parseable arguments"

  def install_formula_version(name, version, linked: false, source: {})
    keg_path = HOMEBREW_CELLAR/name/version
    keg_path.mkpath
    tab = Tab.empty
    tab.tabfile = keg_path/AbstractTab::FILENAME
    tab.source.merge!(source)
    tab.write
    return unless linked

    (HOMEBREW_LINKED_KEGS/name).parent.mkpath
    FileUtils.ln_s(keg_path, HOMEBREW_LINKED_KEGS/name)
  end

  def write_formula(name, content)
    Formulary.find_formula_in_tap(name, CoreTap.instance).tap do |path|
      path.dirname.mkpath
      path.write <<~RUBY
        class #{Formulary.class_s(name)} < Formula
        #{content.gsub(/^(?!$)/, "  ")}
        end
      RUBY
      CoreTap.instance.clear_cache
    end
  end

  def install_head_formula(commit)
    write_formula "head-formula", <<~RUBY
      url "https://brew.sh/head-formula-1.1"
      head "https://brew.sh/head-formula.git", using: :git
    RUBY
    install_formula_version "head-formula", "HEAD-#{commit}",
                            source: { "spec" => "head", "versions" => { "stable" => "1.0", "head" => "HEAD" } }
  end

  it "compares installed versions without running tap code", :no_api do
    write_formula "demo", <<~RUBY
      url "https://example.org/demo-2.0.tar.gz"
      livecheck { raise "unexpected livecheck" }
    RUBY
    install_formula_version "demo", "1.0"
    expect { described_class.new(["--formula", "demo"]).run }.to output(/demo/).to_stdout
  end

  it "reports unsupported version metadata instead of silently skipping an installed formula", :no_api do
    write_formula "demo", <<~RUBY
      url "https://example.org/demo-2.0.tar.gz"
      version ENV.fetch("DYNAMIC_VERSION", "2.0")
    RUBY
    install_formula_version "demo", "1.0"
    write_formula "other", 'url "https://example.org/other-2.0.tar.gz"'
    install_formula_version "other", "1.0"
    expect { described_class.new(["--formula"]).run }
      .to output(/other/).to_stdout.and output(/demo.*metadata/).to_stderr
  end

  it "lists only vulnerable outdated formulae in JSON" do
    write_formula "act", <<~RUBY
      url "https://github.com/nektos/act/archive/refs/tags/v0.2.84.tar.gz"
    RUBY
    install_formula_version "act", "0.2.80"
    FileUtils.cp(TEST_FIXTURE_DIR/"vulns/sbom.spdx.json", HOMEBREW_CELLAR/"act/0.2.80")
    require "vulns"
    allow(Homebrew::Vulns::OSV).to receive_messages(query_batch:   [[{ "id" => "CVE-TEST" }]],
                                                    vulnerability: { "id" => "CVE-TEST" })

    expect { described_class.new(["--vulnerable", "--json=v2"]).run }
      .to output(/"name": "act"/).to_stdout
  end

  it "rejects cask vulnerability filtering" do
    expect { described_class.new(["--vulnerable", "--cask"]) }.to raise_error(UsageError)
  end

  it "requires --vulnerable for severity filtering" do
    expect { described_class.new(["--severity=high"]) }.to raise_error(UsageError)
  end

  it "requires one named argument with --minimum-version" do
    expect { described_class.new(["--minimum-version=1.2.3"]).run }
      .to raise_error(UsageError, /`--minimum-version` requires exactly one formula or cask argument/)
  end

  it "rejects multiple named arguments with --minimum-version" do
    expect { described_class.new(["foo", "bar", "--minimum-version=1.2.3"]).run }
      .to raise_error(UsageError, /`--minimum-version` requires exactly one formula or cask argument/)
  end

  test_each([[], ["--fetch-HEAD"], ["--minimum-version=1.2.3"]]) do |args|
    it "excludes disabled formulae with #{args.inspect}" do
      f = formula("disabled") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/disabled-1.2.3.tar.gz"
        disable! date: Date.today.to_s, because: :does_not_build
      end
      install_formula_version f.name, "1.2.2"

      expect(described_class.new(args).select_outdated([f])).to be_empty
    end
  end

  it "includes outdated formulae before their disable date" do
    f = formula("deprecated") do
      T.bind(self, T.class_of(Formula))
      url "https://brew.sh/deprecated-1.2.3.tar.gz"
      disable! date: (Date.today + 1).to_s, because: :does_not_build
    end
    install_formula_version f.name, "1.2.2"

    expect(described_class.new([]).select_outdated([f])).to eq([f])
  end

  describe "#select_outdated", :cask do
    test_each([[], ["--greedy"], ["--minimum-version=1.2.3"]]) do |args|
      it "excludes disabled casks with #{args.inspect}" do
        cask = Cask::Cask.new("disabled") do
          version "1.2.3"
          disable! date: Date.today.to_s, because: :fails_gatekeeper_check
        end
        allow(cask).to receive(:installed_version).and_return("1.2.2")

        expect(described_class.new(args).select_outdated([cask])).to be_empty
      end
    end

    it "includes outdated casks before their disable date" do
      cask = Cask::Cask.new("deprecated") do
        version "1.2.3"
        disable! date: (Date.today + 1).to_s, because: :fails_gatekeeper_check
      end
      allow(cask).to receive(:installed_version).and_return("1.2.2")

      expect(described_class.new([]).select_outdated([cask])).to eq([cask])
    end
  end

  it "excludes non-outdated auto-updating casks without --greedy-auto-updates", :aggregate_failures, :cask do
    cask = Cask::CaskLoader.from_path(cask_path("auto-updates"))
    cmd = described_class.new([])

    expect(cask).to receive(:outdated?).with(greedy: false, greedy_latest: false, greedy_auto_updates: false)
                                       .and_return(false)
    expect(cmd.select_outdated([cask])).to be_empty
  end

  it "checks auto-updating casks with --greedy-auto-updates", :aggregate_failures, :cask do
    cask = Cask::CaskLoader.from_path(cask_path("auto-updates"))
    cmd = described_class.new(["--greedy-auto-updates"])

    expect(cask).to receive(:outdated?).with(greedy: false, greedy_latest: false, greedy_auto_updates: true)
                                       .and_return(true)
    expect(cmd.select_outdated([cask])).to eq([cask])
  end

  it "excludes auto-updating casks when auto-update upgrades are disabled", :cask do
    InstallHelper.stub_cask_installation(Cask::CaskLoader.from_path(cask_path("outdated/auto-updates")))

    info_plist = Pathname(Cask::CaskLoader.from_path(cask_path("auto-updates")).config.appdir)
                 .join("MyFancyApp.app/Contents/Info.plist")
    write_test_file(info_plist, <<~PLIST)
      <?xml version="1.0" encoding="UTF-8"?>
      <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
      <plist version="1.0">
      <dict>
        <key>CFBundleShortVersionString</key>
        <string>2.57</string>
        <key>CFBundleVersion</key>
        <string>2057</string>
      </dict>
      </plist>
    PLIST

    ENV["HOMEBREW_NO_UPGRADE_AUTO_UPDATES_CASKS"] = "1"
    expect { described_class.new(["--cask"]).run }
      .not_to output.to_stdout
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

    it "does not fail for the named cask" do
      expect { described_class.new(["--cask", "removed-cask"]).run }
        .not_to output.to_stdout
    end
  end

  it "outputs JSON for outdated formulae and casks", :cask, :integration_test do
    setup_test_formula "testball"
    (HOMEBREW_CELLAR/"testball/0.0.1/foo").mkpath
    InstallHelper.stub_cask_installation(Cask::CaskLoader.from_path(cask_path("outdated/local-caffeine")))

    expected_json = JSON.pretty_generate({
      formulae: [{
        name:               "testball",
        installed_versions: ["0.0.1"],
        current_version:    "0.1",
        pinned:             false,
        pinned_version:     nil,
      }],
      casks:    [{
        name:               "local-caffeine",
        installed_versions: ["1.2.2"],
        current_version:    "1.2.3",
        pinned:             false,
        pinned_version:     nil,
      }],
    })

    expect { brew "outdated", "--json=v2" }
      .to output("#{expected_json}\n").to_stdout
      .and be_a_success
  end

  it "reports a formula installed below the minimum version", :aggregate_failures do
    write_formula "minimum-version-formula", <<~RUBY
      url "https://brew.sh/minimum-version-formula-1.2.3"
    RUBY
    install_formula_version "minimum-version-formula", "1.2.2"

    expect { described_class.new(["minimum-version-formula", "--min-version=1.2.3"]).run }
      .to output("minimum-version-formula\n").to_stdout
    expect(Homebrew).to have_failed
  end

  it "does not report a formula installed at --minimum-version" do
    write_formula "minimum-version-formula", <<~RUBY
      url "https://brew.sh/minimum-version-formula-1.2.3"
    RUBY
    install_formula_version "minimum-version-formula", "1.2.3", linked: true

    expect { described_class.new(["minimum-version-formula", "--minimum-version=1.2.3"]).run }
      .not_to output.to_stdout
  end

  it "reports a cask installed below --minimum-version", :aggregate_failures, :cask do
    InstallHelper.stub_cask_installation(Cask::CaskLoader.from_path(cask_path("outdated/local-caffeine")))

    expect { described_class.new(["--cask", "local-caffeine", "--minimum-version=1.2.3"]).run }
      .to output("local-caffeine\n").to_stdout
    expect(Homebrew).to have_failed
  end

  it "does not report a cask installed at --minimum-version", :cask do
    InstallHelper.stub_cask_installation(Cask::CaskLoader.from_path(cask_path("local-caffeine")))

    expect { described_class.new(["--cask", "local-caffeine", "--minimum-version=1.2.3"]).run }
      .not_to output.to_stdout
  end

  it "raises UsageError for an invalid cask --minimum-version", :cask do
    InstallHelper.stub_cask_installation(Cask::CaskLoader.from_path(cask_path("local-caffeine")))

    expect { described_class.new(["--cask", "local-caffeine", "--minimum-version=1/2"]).run }
      .to raise_error(UsageError, %r{invalid `--minimum-version`: 1/2})
  end

  it "does not report an uninstalled formula with --minimum-version" do
    write_formula "minimum-version-formula", <<~RUBY
      url "https://brew.sh/minimum-version-formula-1.2.3"
    RUBY

    expect { described_class.new(["minimum-version-formula", "--minimum-version=1.2.3"]).run }
      .not_to output.to_stdout
  end

  it "outputs JSON for a formula installed below --minimum-version", :aggregate_failures do
    write_formula "minimum-version-formula", <<~RUBY
      url "https://brew.sh/minimum-version-formula-1.2.3"
    RUBY
    install_formula_version "minimum-version-formula", "1.2.2"

    expected_json = JSON.pretty_generate({
      formulae: [{
        name:               "minimum-version-formula",
        installed_versions: ["1.2.2"],
        current_version:    "1.2.3",
        pinned:             false,
        pinned_version:     nil,
      }],
      casks:    [],
    })

    expect { described_class.new(["minimum-version-formula", "--minimum-version=1.2.3", "--json=v2"]).run }
      .to output("#{expected_json}\n").to_stdout
    expect(Homebrew).to have_failed
  end

  it "outputs JSON for a cask installed below --minimum-version", :aggregate_failures, :cask do
    InstallHelper.stub_cask_installation(Cask::CaskLoader.from_path(cask_path("outdated/local-caffeine")))

    expected_json = JSON.pretty_generate({
      formulae: [],
      casks:    [{
        name:               "local-caffeine",
        installed_versions: ["1.2.2"],
        current_version:    "1.2.3",
        pinned:             false,
        pinned_version:     nil,
      }],
    })

    expect { described_class.new(["--cask", "local-caffeine", "--minimum-version=1.2.3", "--json=v2"]).run }
      .to output("#{expected_json}\n").to_stdout
    expect(Homebrew).to have_failed
  end

  it "rejects --json=v1" do
    expect { described_class.new(["--json=v1"]).run }
      .to output(/`brew outdated --json=v1` is no longer supported/).to_stderr
      .and raise_error(SystemExit)
  end

  it "lists only outdated formulae with --formula", :cask do
    write_formula "outdated-formula", <<~RUBY
      url "https://brew.sh/outdated-formula-1.2.3"
    RUBY
    install_formula_version "outdated-formula", "1.2.2"
    InstallHelper.stub_cask_installation(Cask::CaskLoader.from_path(cask_path("outdated/local-caffeine")))

    expect { described_class.new(["--formula"]).run }.to output("outdated-formula\n").to_stdout
  end

  context "when verbose" do
    before { allow(Context).to receive(:current).and_return(Context::ContextStruct.new(verbose: true)) }

    it "prints the installed and current versions of an outdated formula" do
      write_formula "outdated-formula", <<~RUBY
        url "https://brew.sh/outdated-formula-1.2.3"
      RUBY
      install_formula_version "outdated-formula", "1.2.1"
      install_formula_version "outdated-formula", "1.2.2"

      expect { described_class.new(["--formula"]).run }
        .to output("outdated-formula (1.2.1, 1.2.2) < 1.2.3\n").to_stdout
    end

    it "prints the version an outdated formula is pinned at" do
      write_formula "outdated-formula", <<~RUBY
        url "https://brew.sh/outdated-formula-1.2.3"
      RUBY
      install_formula_version "outdated-formula", "1.2.2"
      Formula["outdated-formula"].pin

      expect { described_class.new(["--formula"]).run }
        .to output("outdated-formula (1.2.2) < 1.2.3 [pinned at 1.2.2]\n").to_stdout
    end

    it "prints the minimum version a formula is installed below" do
      write_formula "minimum-version-formula", <<~RUBY
        url "https://brew.sh/minimum-version-formula-2.0.0"
      RUBY
      install_formula_version "minimum-version-formula", "1.2.2"

      expect { described_class.new(["minimum-version-formula", "--minimum-version=1.2.3"]).run }
        .to output("minimum-version-formula (1.2.2) < 1.2.3\n").to_stdout
    end

    it "prints the formula that the alias used for installation now points to", :no_api do
      write_formula "old-formula", <<~RUBY
        url "https://brew.sh/old-formula-1.0"
      RUBY
      new_formula_path = write_formula "new-formula", <<~RUBY
        url "https://brew.sh/new-formula-2.0"
      RUBY
      alias_path = CoreTap.instance.alias_dir/"aliased-formula"
      alias_path.dirname.mkpath
      FileUtils.ln_s new_formula_path, alias_path
      CoreTap.instance.clear_cache
      install_formula_version "old-formula", "1.0", source: { "path" => alias_path.to_s }

      expect { described_class.new(["--formula"]).run }
        .to output("old-formula (1.0) < new-formula (2.0)\n").to_stdout
    end

    it "prints the latest commit of an outdated HEAD formula" do
      install_head_formula "1234567"
      allow_any_instance_of(GitDownloadStrategy).to receive(:last_commit).and_return("7654321")

      expect { described_class.new(["--formula"]).run }
        .to output("head-formula (HEAD-1234567) < HEAD-7654321\n").to_stdout
    end

    it "prints `latest HEAD` for an outdated HEAD formula whose commit is unchanged" do
      install_head_formula "1234567"
      allow_any_instance_of(GitDownloadStrategy).to receive(:last_commit).and_return("1234567")

      expect { described_class.new(["--formula"]).run }
        .to output("head-formula (HEAD-1234567) < latest HEAD\n").to_stdout
    end

    it "prints the installed and current versions of an outdated cask", :cask do
      InstallHelper.stub_cask_installation(Cask::CaskLoader.from_path(cask_path("outdated/local-caffeine")))

      expect { described_class.new(["--cask"]).run }.to output("local-caffeine (1.2.2) != 1.2.3\n").to_stdout
    end

    it "prints the minimum version a pinned cask is installed below", :cask do
      cask = Cask::CaskLoader.from_path(cask_path("outdated/local-caffeine"))
      InstallHelper.stub_cask_installation(cask)
      cask.pin

      expect { described_class.new(["--cask", "local-caffeine", "--minimum-version=1.2.3"]).run }
        .to output("local-caffeine (1.2.2) < 1.2.3 [pinned at 1.2.2]\n").to_stdout
    end
  end

  it "outputs `HEAD` as the current version of a HEAD formula named with its tap in JSON" do
    install_head_formula "1234567"

    expect { described_class.new(["homebrew/core/head-formula", "--json=v2"]).run }
      .to output(/"installed_versions": \[\s*"HEAD-1234567"\s*\],\s*"current_version": "HEAD",/).to_stdout
  end
end
