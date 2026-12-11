# typed: true
# frozen_string_literal: true

require "test_runner_formula"
require "test/support/fixtures/testball"

RSpec.describe TestRunnerFormula do
  let(:testball) { Testball.new }

  describe "#initialize" do
    it "enables the Formulary factory cache" do
      described_class.new(testball)
      expect(Formulary.factory_cached?).to be(true)
    end
  end

  describe "#name" do
    it "returns the wrapped Formula's name" do
      expect(described_class.new(testball).name).to eq(testball.name)
    end
  end

  describe "#include_uninstalled" do
    specify do
      expect(described_class.new(testball).include_uninstalled).to be(false)
      expect(described_class.new(testball, include_uninstalled: true).include_uninstalled).to be(true)
    end
  end

  describe "#formula" do
    it "returns the wrapped Formula" do
      expect(described_class.new(testball).formula).to eq(testball)
    end
  end

  describe "#macos_only?" do
    context "when a formula requires macOS" do
      it "returns true" do
        expect(runner_with(:macos).macos_only?).to be(true)
      end
    end

    context "when a formula does not require macOS" do
      it "returns false" do
        expect(described_class.new(testball).macos_only?).to be(false)
        expect(runner_with(:linux).macos_only?).to be(false)
        expect(runner_with({ arch: :x86_64 }).macos_only?).to be(false)
        expect(runner_with({ arch: :arm64 }).macos_only?).to be(false)
      end
    end

    context "when a formula requires only a minimum version of macOS" do
      it "returns true" do
        expect(runner_with({ macos: :ventura }).macos_only?).to be(true)
      end
    end
  end

  describe "#macos_compatible?" do
    context "when a formula is compatible with macOS" do
      it "returns true" do
        expect(described_class.new(testball).macos_compatible?).to be(true)
        expect(runner_with(:macos).macos_compatible?).to be(true)
        expect(runner_with({ arch: :x86_64 }).macos_compatible?).to be(true)
        expect(runner_with({ arch: :arm64 }).macos_compatible?).to be(true)
      end
    end

    context "when a formula requires only a minimum version of macOS" do
      it "returns false" do
        expect(runner_with({ macos: :ventura }).macos_compatible?).to be(true)
      end
    end

    context "when a formula is not compatible with macOS" do
      it "returns false" do
        expect(runner_with(:linux).macos_compatible?).to be(false)
      end
    end
  end

  describe "#linux_only?" do
    context "when a formula requires Linux" do
      it "returns true" do
        expect(runner_with(:linux).linux_only?).to be(true)
      end
    end

    context "when a formula does not require Linux" do
      it "returns false" do
        expect(described_class.new(testball).linux_only?).to be(false)
        expect(runner_with(:macos).linux_only?).to be(false)
        expect(runner_with({ arch: :x86_64 }).linux_only?).to be(false)
        expect(runner_with({ arch: :arm64 }).linux_only?).to be(false)
        expect(runner_with({ macos: :ventura }).linux_only?).to be(false)
      end
    end
  end

  describe "#linux_compatible?" do
    context "when a formula is compatible with Linux" do
      it "returns true" do
        expect(described_class.new(testball).linux_compatible?).to be(true)
        expect(runner_with(:linux).linux_compatible?).to be(true)
        expect(runner_with({ arch: :x86_64 }).linux_compatible?).to be(true)
        expect(runner_with({ arch: :arm64 }).linux_compatible?).to be(true)
      end
    end

    context "when a formula is not compatible with Linux" do
      it "returns false" do
        expect(runner_with(:macos).linux_compatible?).to be(false)
        expect(runner_with({ macos: :ventura }).linux_compatible?).to be(false)
      end
    end
  end

  describe "#x86_64_only?" do
    context "when a formula requires an Intel architecture" do
      it "returns true" do
        expect(runner_with({ arch: :x86_64 }).x86_64_only?).to be(true)
      end
    end

    context "when a formula requires a non-Intel architecture" do
      it "returns false" do
        expect(runner_with({ arch: :arm64 }).x86_64_only?).to be(false)
      end
    end

    context "when a formula does not require a specific architecture" do
      it "returns false" do
        expect(described_class.new(testball).x86_64_only?).to be(false)
        expect(runner_with(:macos).x86_64_only?).to be(false)
        expect(runner_with(:linux).x86_64_only?).to be(false)
        expect(runner_with({ macos: :ventura }).x86_64_only?).to be(false)
      end
    end
  end

  describe "#x86_64_compatible?" do
    context "when a formula is compatible with the Intel architecture" do
      it "returns true" do
        expect(described_class.new(testball).x86_64_compatible?).to be(true)
        expect(runner_with(:macos).x86_64_compatible?).to be(true)
        expect(runner_with(:linux).x86_64_compatible?).to be(true)
        expect(runner_with({ arch: :x86_64 }).x86_64_compatible?).to be(true)
        expect(runner_with({ macos: :ventura }).x86_64_compatible?).to be(true)
      end
    end

    context "when a formula is not compatible with the Intel architecture" do
      it "returns false" do
        expect(runner_with({ arch: :arm64 }).x86_64_compatible?).to be(false)
      end
    end
  end

  describe "#arm64_only?" do
    context "when a formula requires an ARM64 architecture" do
      it "returns true" do
        expect(runner_with({ arch: :arm64 }).arm64_only?).to be(true)
      end
    end

    context "when a formula requires a non-ARM64 architecture" do
      it "returns false" do
        expect(runner_with({ arch: :x86_64 }).arm64_only?).to be(false)
      end
    end

    context "when a formula does not require a specific architecture" do
      it "returns false" do
        expect(described_class.new(testball).arm64_only?).to be(false)
        expect(runner_with(:macos).arm64_only?).to be(false)
        expect(runner_with(:linux).arm64_only?).to be(false)
        expect(runner_with({ macos: :ventura }).arm64_only?).to be(false)
      end
    end
  end

  describe "#arm64_compatible?" do
    context "when a formula is compatible with an ARM64 architecture" do
      it "returns true" do
        expect(described_class.new(testball).arm64_compatible?).to be(true)
        expect(runner_with(:macos).arm64_compatible?).to be(true)
        expect(runner_with(:linux).arm64_compatible?).to be(true)
        expect(runner_with({ arch: :arm64 }).arm64_compatible?).to be(true)
        expect(runner_with({ macos: :ventura }).arm64_compatible?).to be(true)
      end
    end

    context "when a formula is not compatible with an ARM64 architecture" do
      it "returns false" do
        expect(runner_with({ arch: :x86_64 }).arm64_compatible?).to be(false)
      end
    end
  end

  describe "#versioned_macos_requirement" do
    it "returns a MacOSRequirement with a specified version" do
      requirement = runner_with({ macos: :ventura }).versioned_macos_requirement
      expect(requirement).to be_a(MacOSRequirement)
      expect(requirement&.version_specified?).to be(true)
    end

    context "when a formula has an unversioned MacOSRequirement" do
      it "returns nil" do
        expect(runner_with(:macos).versioned_macos_requirement).to be_nil
      end
    end

    context "when a formula has no declared MacOSRequirement" do
      it "returns nil" do
        expect(described_class.new(testball).versioned_macos_requirement).to be_nil
        expect(runner_with(:linux).versioned_macos_requirement).to be_nil
        expect(runner_with({ arch: :x86_64 }).versioned_macos_requirement).to be_nil
        expect(runner_with({ arch: :arm64 }).versioned_macos_requirement).to be_nil
      end
    end
  end

  describe "#compatible_with?" do
    context "when a formula has a versioned MacOSRequirement" do
      it "returns true when passed a compatible macOS version" do
        expect(runner_with({ macos: :ventura }).compatible_with?(MacOSVersion.new("13")))
          .to be(true)
      end

      it "returns false when passed an incompatible macOS version" do
        expect(runner_with({ macos: :ventura }).compatible_with?(MacOSVersion.new("11")))
          .to be(false)
      end
    end

    context "when a formula has an unversioned MacOSRequirement" do
      it "returns true" do
        MacOSVersion::SYMBOLS.each_value do |v|
          version = MacOSVersion.new(v)
          expect(runner_with(:macos).compatible_with?(version)).to be(true)
        end
      end
    end

    context "when a formula has no declared MacOSRequirement" do
      it "returns true" do
        MacOSVersion::SYMBOLS.each_value do |v|
          version = MacOSVersion.new(v)
          expect(described_class.new(testball).compatible_with?(version)).to be(true)
          expect(runner_with(:linux).compatible_with?(version)).to be(true)
          expect(runner_with({ arch: :x86_64 }).compatible_with?(version)).to be(true)
          expect(runner_with({ arch: :arm64 }).compatible_with?(version)).to be(true)
        end
      end
    end
  end

  describe "#compatible_with_tag?" do
    let(:platform_specific_software) { described_class.new(Formulary.factory("platform-specific-software")) }

    before do
      allow(Formulary).to receive(:factory).with("platform-specific-software") do
        formula "platform-specific-software" do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/platform-specific-software-1.0.tar.gz"

          on_linux do
            depends_on arch: :x86_64
          end

          on_sequoia :or_older do
            depends_on arch: :x86_64
          end
        end
      end
    end

    context "when a formula requires an Intel architecture only on Linux" do
      it "returns false for ARM64 Linux" do
        expect(platform_specific_software.compatible_with_tag?(Utils::Bottles::Tag.from_symbol(:arm64_linux)))
          .to be(false)
      end
    end

    context "when a formula requires an Intel architecture only on older macOS versions" do
      it "returns true for newer ARM64 macOS" do
        expect(platform_specific_software.compatible_with_tag?(Utils::Bottles::Tag.from_symbol(:arm64_tahoe)))
          .to be(true)
      end

      it "returns false for older ARM64 macOS" do
        expect(platform_specific_software.compatible_with_tag?(Utils::Bottles::Tag.from_symbol(:arm64_sequoia)))
          .to be(false)
      end
    end
  end

  describe "#dependents" do
    let(:current_system) do
      current_arch = case Homebrew::SimulateSystem.current_arch
      when :arm then :arm64
      when :intel then :x86_64
      end

      current_platform = case Homebrew::SimulateSystem.current_os
      when :generic then :linux
      else Homebrew::SimulateSystem.current_os
      end

      {
        platform:      current_platform,
        arch:          current_arch,
        macos_version: nil,
      }
    end

    let(:testball_user) { setup_test_runner_formula("testball_user", ["testball"]) }

    context "when a formula has no dependents" do
      it "returns an empty array" do
        expect(described_class.new(testball).dependents(**current_system)).to eq([])
        expect(runner_with(:macos).dependents(**current_system)).to eq([])
        expect(runner_with(:linux).dependents(**current_system)).to eq([])
        expect(runner_with({ arch: :x86_64 }).dependents(**current_system)).to eq([])
        expect(runner_with({ arch: :arm64 }).dependents(**current_system)).to eq([])
        expect(runner_with({ macos: :ventura }).dependents(**current_system)).to eq([])
      end
    end

    context "when a formula has dependents" do
      it "returns an array of direct dependents" do
        recursive_testball_dependent = setup_test_runner_formula("recursive_testball_dependent", ["testball_user"])
        allow(Formula).to receive(:all).and_return([testball_user, recursive_testball_dependent])

        expect(
          described_class.new(testball, include_uninstalled: true).dependents(**current_system).map(&:name),
        ).to eq(["testball_user"])

        expect(
          described_class.new(testball_user, include_uninstalled: true).dependents(**current_system).map(&:name),
        ).to eq(["recursive_testball_dependent"])
      end
    end

    context "with dependents on different platforms" do
      let(:testball_user_ventura) do
        setup_test_runner_formula("testball_user-ventura", ventura: ["testball"])
      end

      test_each([
        [:linux, :x86_64, nil, %w[testball_user testball_user-intel testball_user-linux]],
        [:macos, :x86_64, nil, %w[testball_user testball_user-intel testball_user-macos]],
        [:macos, :arm64, nil, %w[testball_user testball_user-arm testball_user-macos]],
        [:macos, :x86_64, :sonoma, %w[testball_user testball_user-intel testball_user-macos]],
        [:macos, :arm64, :ventura, %w[testball_user testball_user-arm testball_user-macos testball_user-ventura]],
      ]) do |platform, arch, macos_version, expected|
        it "selects dependents for #{platform} on #{arch} with macOS version #{macos_version.inspect}" do
          allow(Formula).to receive(:all) do
            [
              testball_user,
              setup_test_runner_formula("testball_user-intel", intel: ["testball"]),
              setup_test_runner_formula("testball_user-arm", arm: ["testball"]),
              setup_test_runner_formula("testball_user-macos", macos: ["testball"]),
              setup_test_runner_formula("testball_user-linux", linux: ["testball"]),
              testball_user_ventura,
            ]
          end

          expect(described_class.new(testball, include_uninstalled: true)
                                .dependents(platform:, arch:, macos_version:)
                                .map(&:name)
                                .sort).to eq(expected)
        end
      end
    end
  end

  def runner_with(requirement)
    described_class.new(setup_test_runner_formula("with-requirement", [requirement]))
  end

  def setup_test_runner_formula(name, dependencies = [], **kwargs)
    formula name do
      T.bind(self, T.class_of(Formula))
      url "https://brew.sh/#{name}-1.0.tar.gz"
      dependencies.each { |dependency| depends_on dependency }

      kwargs.each do |k, v|
        public_send(:"on_#{k}") do
          v.each do |dep|
            depends_on dep
          end
        end
      end
    end
  end
end
