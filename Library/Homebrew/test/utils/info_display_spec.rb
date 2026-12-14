# typed: true
# frozen_string_literal: true

require "utils/info_display"

RSpec.describe Utils::InfoDisplay do
  describe ".package_summary" do
    let(:cask) { Cask::Cask.new("example") { version "2.0" } }

    it "formats the supplied title" do
      expect(described_class.package_summary(
               formula_or_cask: cask,
               title: Utils::InfoDisplay::Title.new(
                 display_names: ["Example"], version: "2.0",
                 installed_version: "1.0", installed: true, outdated: true, auto_updates: true
               ),
               installation_status: ["Installed"], source_url: nil,
               installed_versions: [], verbose: false
             )).to eq("==> example (Example): 1.0 → 2.0 (auto updates)\nInstalled")
    end

    it "marks an incompatible package with ⊘ and `(incompatible)`" do
      allow($stdout).to receive(:tty?).and_return(true)
      allow(cask).to receive(:incompatible?).and_return(true)

      expect(described_class.package_summary(
               formula_or_cask: cask, title: Utils::InfoDisplay::Title.new(version: "2.0"),
               installation_status: [], source_url: nil, installed_versions: [], verbose: false
             )).to match(/\A.*example.*⊘.*\(incompatible\).*: 2\.0/)
    end

    it "lists only installed conflicts under a warning heading" do
      ENV["HOMEBREW_COLOR"] = "1"
      allow(described_class).to receive(:package_conflicts).with(cask)
                                                           .and_return([["coreutils"], ["b2sum", "coreutils"]])

      expect(described_class.package_summary(
               formula_or_cask: cask, title: Utils::InfoDisplay::Title.new(version: "2.0"),
               installation_status: [], source_url: nil, installed_versions: [], verbose: false
             )).to end_with(": 2.0\n#{Formatter.warning("Conflicts with installed:")}\n  coreutils")
    end

    it "places cask metadata after the source" do
      allow(described_class).to receive(:metadata_lines).with(cask, installed: true).and_return(["Pinned: 1.0"])

      expect(described_class.package_summary(
               formula_or_cask: cask,
               title: Utils::InfoDisplay::Title.new(version: "2.0", installed: true),
               installation_status: ["Installed"],
               source_url: "https://example.com/cask.rb", installed_versions: [], verbose: false
             )).to eq("==> example: 2.0\nInstalled\nFrom: https://example.com/cask.rb\nPinned: 1.0")
    end
  end

  describe ".package_conflicts" do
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
      expect(described_class.package_conflicts(test_formula))
        .to eq([[], ["missing", "user/tap/zlib (because both install the same library)"]])
    end

    it "lists ambiguous and untrusted conflicts by their declared names" do
      allow(Formulary).to receive(:factory).with("zlib").and_raise(TapFormulaAmbiguityError.new("zlib", []))
      allow(Formulary).to receive(:factory).with("missing").and_raise(Homebrew::UntrustedTapError, "untrusted")

      expect(described_class.package_conflicts(test_formula))
        .to eq([[], ["missing", "zlib (because both install the same library)"]])
    end

    it "returns an installed conflict that cannot be loaded" do
      allow(Formulary).to receive(:factory).with("missing").and_raise(Homebrew::UntrustedTapError, "untrusted")
      (HOMEBREW_CELLAR/"missing/1.0").mkpath

      expect(described_class.package_conflicts(test_formula))
        .to eq([["missing"], ["missing", "user/tap/zlib (because both install the same library)"]])
    end

    it "returns no conflicts when none are declared" do
      allow(test_formula).to receive(:conflicts).and_return([])

      expect(described_class.package_conflicts(test_formula)).to eq([[], []])
    end

    it "sorts the conflicts of a cask and returns the installed ones", :cask do
      InstallHelper.stub_cask_installation(Cask::CaskLoader.load("local-caffeine"))
      cask = Cask::Cask.new("example") do
        version "2.0"
        conflicts_with cask: "local-transmission"
        conflicts_with cask: "local-caffeine"
      end

      expect(described_class.package_conflicts(cask))
        .to eq([["local-caffeine"], ["local-caffeine", "local-transmission"]])
    end
  end

  describe ".package_title" do
    it "formats formula version, status and attributes" do
      title = Utils::InfoDisplay::Title.new(
        version: "2.0", installed_version: "1.0", installed: true,
        outdated: true, stable: true, bottled: true, head: true, keg_only: true
      )

      expect(described_class.package_title(title, name: "example"))
        .to eq("==> example: 1.0 → stable 2.0 (bottled), HEAD [keg-only]")
    end

    it "formats cask names and automatic updates" do
      title = Utils::InfoDisplay::Title.new(
        display_names: ["Example", "Another"], version: "2.0",
        installed_version: "1.0", installed: true, outdated: true, auto_updates: true
      )

      expect(described_class.package_title(title, name: "example"))
        .to eq("==> example (Example, Another): 1.0 → 2.0 (auto updates)")
    end

    it "formats a HEAD-only outdated formula" do
      title = Utils::InfoDisplay::Title.new(
        installed_version: "1.0", installed: true, outdated: true, head: true,
      )

      expect(described_class.package_title(title, name: "example")).to eq("==> example: 1.0 → HEAD")
    end
  end

  describe ".requirements_section" do
    it "omits an empty section" do
      expect(described_class.requirements_section([])).to be_nil
    end

    it "groups requirements in order and optionally removes the Linux alternative" do
      allow($stdout).to receive(:tty?).and_return(false)
      required = MacOSRequirement.new
      build = ArchRequirement.new([:arm64])
      optional = ArchRequirement.new([:x86_64])
      allow(required).to receive_messages(display_s: "macOS (or Linux)", satisfied?: true)
      allow(build).to receive_messages(display_s: "build architecture", build?: true, required?: false,
                                       satisfied?: true)
      allow(optional).to receive_messages(display_s: "optional architecture", optional?: true, required?: false,
                                          satisfied?: false)

      expect(described_class.requirements_section([optional, required, build], omit_macos_linux: true))
        .to eq("==> Requirements\nBuild: build architecture\nRequired: macOS\nOptional: optional architecture")
    end

    it "retains the Linux alternative by default" do
      allow($stdout).to receive(:tty?).and_return(false)
      requirement = MacOSRequirement.new
      allow(requirement).to receive_messages(display_s: "macOS (or Linux)", satisfied?: true)

      expect(described_class.requirements_section([requirement]))
        .to eq("==> Requirements\nRequired: macOS (or Linux)")
    end
  end
end
