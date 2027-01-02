# typed: strict
# frozen_string_literal: true

require "cmd/doctor"
require "cmd/shared_examples/args_parse"

RSpec.describe Homebrew::Cmd::Doctor do
  it_behaves_like "parseable arguments"

  specify "check_integration_test", :integration_test do
    expect { brew "doctor", "check_integration_test" }
      .to output(/This is an integration test/).to_stderr
  end

  specify "prints json when requested", :every_os, :needs_utils_curl do
    ENV["HOMEBREW_GITHUB_API_TOKEN"] = "test-token"
    cmd = described_class.new(["--json"])

    expect { cmd.run }
      .to output(/"tier": 1/).to_stdout
  end

  it "lists the available checks with --list-checks" do
    expect { described_class.new(["--list-checks"]).run }
      .to output(/^check_access_directories\n/).to_stdout
  end

  it "fails for an unknown check", :aggregate_failures do
    expect { described_class.new(["check_nothing"]).run }.to output(
      "Error: Unknown check 'check_nothing'. Run `brew doctor --list-checks` to see available checks.\n",
    ).to_stderr
    expect(Homebrew).to have_failed
  end

  context "with separate prefix and repository Cellars" do
    before do
      stub_const("HOMEBREW_PREFIX", mktmpdir)
      stub_const("HOMEBREW_REPOSITORY", HOMEBREW_PREFIX/"Homebrew")
      stub_const("HOMEBREW_CELLAR", HOMEBREW_REPOSITORY/"Cellar")
      HOMEBREW_CELLAR.mkpath
    end

    it "identifies the active Cellar and suggests listing its formulae before deleting it" do
      (HOMEBREW_PREFIX/"Cellar").mkpath
      cellar = Regexp.escape(HOMEBREW_CELLAR.to_s)
      expect { described_class.new(["check_multiple_cellars", "--json"]).run }
        .to output(/Using #{cellar} and.*"commands": \[\s*"ls #{cellar}",\s*"rm -rf #{cellar}"\s*\]/m).to_stdout
    end

    it "explains how to switch to the prefix Cellar" do
      (HOMEBREW_PREFIX/"Cellar").mkpath
      expect { described_class.new(["check_multiple_cellars"]).run }
        .to output(a_string_including("Delete #{HOMEBREW_CELLAR} to use #{HOMEBREW_PREFIX}/Cellar.")).to_stderr
    end

    it "ignores two paths to the same Cellar" do
      (HOMEBREW_PREFIX/"Cellar").make_symlink(HOMEBREW_CELLAR)
      expect(Homebrew::Diagnostic::Checks.new.check_multiple_cellars).to be_nil
    end
  end

  context "with a third-party wrapper" do
    before do
      allow(OS).to receive(:third_party_homebrew).and_return(OS::ThirdPartyHomebrew.new(issues_url: "https://example.com/support"))
    end

    it "reports Tier 3 and directs wrapper problems to the provider" do
      allow(Tty).to receive(:color?).and_return(false)
      expect { described_class.new(["check_for_third_party_homebrew"]).run }.to output(<<~EOS).to_stdout
        This is a Tier 3 configuration:
          https://docs.brew.sh/Support-Tiers#tier-3
        Report problems specific to this configuration to the third-party provider.
          https://example.com/support
      EOS
    end

    it "reports Tier 3 in JSON" do
      expect { described_class.new(["check_for_third_party_homebrew", "--json"]).run }
        .to output(/"tier": 3.*"links": \[\]/m).to_stdout
    end
  end

  it "warns about an installed inventory tool at the host's usual tier" do
    inventory = OS::ThirdPartyHomebrew.new(presence_file: __FILE__)
    stub_const("OS::ThirdPartyHomebrew::CONFIGURATIONS", { inventory: })
    allow(OS).to receive(:third_party_homebrew).and_return(nil)

    expect { described_class.new(["check_for_installed_homebrew_management_software", "--json"]).run }
      .to output(/"tier": 1.*"text": "Found third-party Homebrew management software on this machine\."/m).to_stdout
  end

  it "runs the inventory check as a non-fatal preinstall warning", :every_os do
    checks = Homebrew::Diagnostic::Checks.new

    expect(checks.preinstall_checks - checks.supported_configuration_checks)
      .to include("check_for_installed_homebrew_management_software")
  end

  it "skips the inventory warning when the management tool owns the installation" do
    manager = OS::ThirdPartyHomebrew.new(presence_file: __FILE__)
    stub_const("OS::ThirdPartyHomebrew::CONFIGURATIONS", { manager: })
    allow(OS).to receive(:third_party_homebrew).and_return(manager)

    expect(Homebrew::Diagnostic::Checks.new.check_for_installed_homebrew_management_software).to be_nil
  end

  context "with a relocatable custom prefix" do
    before do
      allow(Utils::Bottles).to receive(:tag).and_return(Utils::Bottles::Tag.from_symbol(:arm64_tahoe))
      allow(Utils::Bottles.tag).to receive(:default_cellar).and_return(Homebrew::DEFAULT_CELLAR)
      stub_const("HOMEBREW_PREFIX", Pathname("/brew"))
      stub_const("HOMEBREW_CELLAR", HOMEBREW_PREFIX/"Cellar")
    end

    it "does not print a prefix warning or support tier" do
      expect { described_class.new(["check_homebrew_prefix"]).run }
        .to output("Your system is ready to brew.\n").to_stdout
        .and output("").to_stderr
    end

    it "does not fail" do
      described_class.new(["check_homebrew_prefix", "--quiet"]).run

      expect(Homebrew).not_to be_failed
    end

    it "reports Tier 1 without findings in JSON" do
      expect { described_class.new(["check_homebrew_prefix", "--json"]).run }
        .to output("#{JSON.pretty_generate({ tier: 1, findings: [] })}\n").to_stdout
    end
  end

  [
    [[], 1],
    [[1, 2, 3, 2], 3],
    [[3, :unsupported, 2], :unsupported],
  ].each do |tiers, expected_tier|
    context "with support tiers #{tiers.inspect}" do
      before do
        T.bind(self, RSpec::Core::ExampleGroup)

        checks = Homebrew::Diagnostic::Checks.new
        allow(Homebrew::Diagnostic::Checks).to receive(:new).and_return(checks)
        allow(checks).to receive(:check_access_directories)
          .and_return(tiers.map { |tier| Homebrew::Diagnostic::Finding.new("Configuration warning", tier:) })
      end

      specify "reports one support tier" do
        T.bind(self, RSpec::Core::ExampleGroup)
        expect { described_class.new(["check_access_directories", "--json"]).run }
          .to output(/"tier": #{expected_tier.to_json}/).to_stdout
      end
    end
  end

  specify "check_cask_deprecated_disabled loads installed casks once", :cask do
    cask = instance_double(Cask::Cask, deprecated?: false, disabled?: false)

    expect(Cask::Caskroom).to receive(:casks).once.and_return([cask])

    Homebrew::Diagnostic::Checks.new.check_cask_deprecated_disabled
  end

  describe "#check_missing_deps" do
    before do
      formula = instance_double(Formula, full_name:            "needs-foo",
                                         missing_dependencies: [instance_double(Dependency, to_s: "foo")])
      cask = instance_double(Cask::Cask, full_name: "with-depends-on-everything")
      tab = instance_double(Cask::Tab, runtime_dependencies: {
        "cask"    => [{ "full_name" => "local-caffeine" }],
        "formula" => [{ "full_name" => "unar" }],
      })
      HOMEBREW_CELLAR.mkpath
      allow(Formula).to receive(:installed).and_return([formula])
      allow(Cask::Caskroom).to receive(:casks).and_return([cask])
      allow(Cask::Tab).to receive(:for_cask).with(cask).and_return(tab)
    end

    specify "reports formula and cask dependencies", :cask do
      expect(Homebrew::Diagnostic::Checks.new.check_missing_deps&.to_s)
        .to eq <<~EOS.rstrip
          Some installed formulae or casks are missing dependencies:
            needs-foo: foo
            with-depends-on-everything: local-caffeine unar

          You should `brew install` the missing dependencies:
            brew install --as-dependency foo local-caffeine unar
        EOS
    end
  end

  describe "#check_for_unreadable_installed_formula" do
    before do
      rack = HOMEBREW_CELLAR/"php@7.2"
      rack.mkpath
      (rack/"1.0").mkpath
      allow(Formulary).to receive(:from_rack)
        .with(rack)
        .and_raise(Homebrew::UntrustedTapError, "Refusing to load formula shivammathur/php/php@7.2.")
    end

    specify "skips untrusted installed formulae" do
      expect(Homebrew::Diagnostic::Checks.new.check_for_unreadable_installed_formula).to be_nil
    end
  end

  context "with removed caveats in an installed caskfile", :cask do
    sig { returns(Cask::Installer) }
    let(:installer) do
      cask = Cask::CaskLoader.from_path(cask_path("local-caffeine"))
      InstallHelper.install_with_caskfile(cask)
    end

    sig { returns(Pathname) }
    def installed_caskfile = installer.metadata_subdir/"local-caffeine.json"

    it "has an installed receipt" do
      expect(installed_caskfile).to exist
    end

    context "with the legacy Ruby definition only" do
      before do
        (installer.metadata_subdir/"local-caffeine.rb").write(
          (CoreCaskTap.instance.cask_dir/"local-caffeine.rb").read.sub(
            /^end\n\z/,
            <<~RUBY,
                caveats do
                  discontinued
                end
              end
            RUBY
          ),
        )
        installed_caskfile.unlink

        (CoreCaskTap.instance.cask_dir/"local-caffeine.rb").unlink
        CoreCaskTap.instance.clear_cache
      end

      specify "does not print removed caveats method errors for installed casks" do
        warning = /Unexpected method 'discontinued' called during caveats on Cask local-caffeine\./
        expect { described_class.new(["check_cask_deprecated_disabled"]).run }
          .to not_to_output(warning).to_stderr
      end
    end
  end
end
