# typed: true
# frozen_string_literal: true

require "cmd/outdated"
require "cmd/shared_examples/args_parse"

RSpec.describe Homebrew::Cmd::Outdated do
  it_behaves_like "parseable arguments"

  def install_formula_version(name, version, linked: false)
    keg_path = HOMEBREW_CELLAR/name/version
    keg_path.mkpath
    tab = Tab.empty
    tab.tabfile = keg_path/AbstractTab::FILENAME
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

  context "with JSON output" do
    before do
      write_formula "act", <<~RUBY
        url "https://github.com/nektos/act/archive/refs/tags/v0.2.84.tar.gz"
      RUBY
      install_formula_version "act", "0.2.80"
      FileUtils.cp(TEST_FIXTURE_DIR/"vulns/sbom.spdx.json", HOMEBREW_CELLAR/"act/0.2.80")
      require "vulns"
    end

    it "lists only vulnerable outdated formulae" do
      allow(Homebrew::Vulns::OSV).to receive_messages(query_batch:   [[{ "id" => "CVE-TEST" }]],
                                                      vulnerability: { "id" => "CVE-TEST" })

      expect { described_class.new(["--vulnerable", "--json=v2"]).run }.to output(/"name": "act"/).to_stdout
    end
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
    context "with arguments #{args.inspect}" do
      let(:f) do
        formula("disabled") do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/disabled-1.2.3.tar.gz"
          disable! date: Date.today.to_s, because: :does_not_build
        end
      end

      it "excludes disabled formulae" do
        install_formula_version f.name, "1.2.2"

        expect(described_class.new(args).select_outdated([f])).to be_empty
      end
    end
  end

  context "with a formula before its disable date" do
    let(:f) do
      formula("deprecated") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/deprecated-1.2.3.tar.gz"
        disable! date: (Date.today + 1).to_s, because: :does_not_build
      end
    end

    it "includes the outdated formula" do
      install_formula_version f.name, "1.2.2"

      expect(described_class.new([]).select_outdated([f])).to eq([f])
    end
  end

  describe "#select_outdated", :cask do
    test_each([[], ["--greedy"], ["--minimum-version=1.2.3"]]) do |args|
      context "with cask arguments #{args.inspect}" do
        let(:cask) do
          Cask::Cask.new("disabled") do
            version "1.2.3"
            disable! date: Date.today.to_s, because: :fails_gatekeeper_check
          end
        end

        it "excludes disabled casks" do
          allow(cask).to receive(:installed_version).and_return("1.2.2")

          expect(described_class.new(args).select_outdated([cask])).to be_empty
        end
      end
    end

    context "with a cask before its disable date" do
      let(:cask) do
        Cask::Cask.new("deprecated") do
          version "1.2.3"
          disable! date: (Date.today + 1).to_s, because: :fails_gatekeeper_check
        end
      end

      it "includes the outdated cask" do
        allow(cask).to receive(:installed_version).and_return("1.2.2")

        expect(described_class.new([]).select_outdated([cask])).to eq([cask])
      end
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

  context "when auto-update upgrades are disabled" do
    before do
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
    end

    it "excludes auto-updating casks", :cask do
      expect { described_class.new(["--cask"]).run }.not_to output.to_stdout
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

    it "does not fail for the named cask" do
      expect { described_class.new(["--cask", "removed-cask"]).run }
        .not_to output.to_stdout
    end
  end

  context "for outdated formulae and casks" do
    before do
      setup_test_formula "testball"
      (HOMEBREW_CELLAR/"testball/0.0.1/foo").mkpath
      InstallHelper.stub_cask_installation(Cask::CaskLoader.from_path(cask_path("outdated/local-caffeine")))
    end

    it "outputs JSON", :cask, :integration_test do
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

  context "for a formula installed below --minimum-version" do
    before do
      write_formula "minimum-version-formula", <<~RUBY
        url "https://brew.sh/minimum-version-formula-1.2.3"
      RUBY
      install_formula_version "minimum-version-formula", "1.2.2"
    end

    it "outputs JSON", :aggregate_failures do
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
end
