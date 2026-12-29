# typed: true
# frozen_string_literal: true

require "utils/info_display"

RSpec.describe Utils::InfoDisplay do
  describe ".collect_cask_dependency_names" do
    it "adds the runtime dependencies of an installed formula dependency" do
      keg = HOMEBREW_CELLAR/"foo/1.0"
      keg.mkpath
      tab = Tab.empty
      tab.tabfile = keg/AbstractTab::FILENAME
      tab.runtime_dependencies = [{ "full_name" => "bar", "version" => "1.0" }]
      tab.write
      cask = Cask::Cask.new("example") { depends_on formula: "foo" }
      formula_dependencies = Set.new

      described_class.collect_cask_dependency_names(cask, formula_dependencies, Set.new, Set.new)

      expect(formula_dependencies).to eq(Set["foo", "bar"])
    end

    it "lists a cask dependency that is unavailable" do
      cask = Cask::Cask.new("example") { depends_on cask: "missing-cask" }
      cask_dependencies = Set.new

      described_class.collect_cask_dependency_names(cask, Set.new, cask_dependencies, Set.new)

      expect(cask_dependencies).to eq(Set["missing-cask"])
    end
  end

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
             )).to eq("==> example (Example): 1.0 → 2.0 (auto updates) (Cask)\nInstalled")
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

      expect(described_class.package_summary(
               formula_or_cask: cask, title: Utils::InfoDisplay::Title.new(version: "2.0"),
               installation_status: [], source_url: nil, installed_versions: [], verbose: false,
               conflicts: ["b2sum", "coreutils"], installed_conflicts: ["coreutils"]
             )).to end_with(": 2.0 (Cask)\n#{Formatter.warning("Conflicts with installed:")}\n  coreutils")
    end

    it "names the tap of a third-party cask" do
      tapped_cask = Cask::Cask.new("example", tap: Tap.fetch("other/tools")) { version "2.0" }

      expect(described_class.package_summary(
               formula_or_cask: tapped_cask, title: Utils::InfoDisplay::Title.new(version: "2.0"),
               installation_status: [], source_url: nil, installed_versions: [], verbose: false
             )).to eq("==> other/tools/example: 2.0 (Cask)\nTap: other/tools")
    end

    it "places cask metadata after the source" do
      allow(described_class).to receive(:metadata_lines).with(cask, installed: true).and_return(["Pinned: 1.0"])

      expect(described_class.package_summary(
               formula_or_cask: cask,
               title: Utils::InfoDisplay::Title.new(version: "2.0", installed: true),
               installation_status: ["Installed"],
               source_url: "https://example.com/cask.rb", installed_versions: [], verbose: false
             )).to eq("==> example: 2.0 (Cask)\nInstalled\nFrom: https://example.com/cask.rb\nPinned: 1.0")
    end
  end

  describe ".metadata_lines" do
    it "omits the pin time when the pin is removed while it is read" do
      allow($stdout).to receive(:tty?).and_return(true)
      pin_path = mktmpdir/"example"
      FileUtils.touch pin_path
      allow(pin_path).to receive(:lstat).and_raise(Errno::ENOENT)
      cask = Cask::Cask.new("example") { version "2.0" }
      allow(cask).to receive_messages(pinned?: true, pinned_version: "1.0", pin_path:)

      expect(described_class.metadata_lines(cask, installed: true)).to eq(["Pinned: 1.0"])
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

    it "names the package type before the keg-only label" do
      title = Utils::InfoDisplay::Title.new(version: "2.0", stable: true, keg_only: true)

      expect(described_class.package_title(title, name: "example", package_type: "Formula"))
        .to eq("==> example: stable 2.0 (Formula) [keg-only]")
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
