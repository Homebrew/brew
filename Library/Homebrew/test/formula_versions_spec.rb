# typed: true
# frozen_string_literal: true

require "formula_versions"

RSpec.describe FormulaVersions do
  subject(:host_macos) do
    Module.new.tap do |macos|
      macos.define_singleton_method(:version) { MacOSVersion.new("15") }
      macos.define_singleton_method(:full_version) { MacOSVersion.new("15.7") }
      macos.define_singleton_method(:sdk_for_formula) do |_formula, _version = nil, **options|
        options.fetch(:check_only_runtime_requirements) ? "runtime" : "all"
      end
      xcode = Module.new.tap { |mod| mod.define_singleton_method(:version) { Version.new("16.4") } }
      macos.const_set(:Xcode, xcode)
    end
  end

  it "loads a deleted formula from its historical path and supplied source" do
    versions = described_class.new(CoreTap.instance.path/"Formula/deleted.rb", repository: CoreTap.instance.path)
    result = versions.formula_at_revision("abc123", source: <<~RUBY) { |old| old.pkg_version.to_s }
      class Deleted < Formula
        url "https://brew.sh/deleted-1.2.tar.gz"
        revision 3
      end
    RUBY

    expect(result).to eq "1.2_3"
  end

  context "with a previously removed formula" do
    let(:current) { formula("readded", url: "https://brew.sh/readded-2.0.tar.gz") }

    let(:repository) { mktmpdir }

    let(:path) { write_test_file(repository/"Formula/readded.rb", "first lifetime\n") }

    let(:git) do
      ["git", "-C", repository.to_s, "-c", "user.name=Test", "-c", "user.email=test@example.test",
       "-c", "commit.gpgSign=false", "-c", "core.hooksPath=/dev/null"]
    end

    let(:first_revision) { Utils.safe_popen_read(*git, "rev-parse", "--short", "HEAD").strip }

    before do
      allow(current).to receive(:tap_path).and_return(path)
      allow(current.tap!).to receive(:path).and_return(repository)

      Utils.safe_popen_read(*git, "init", "--quiet")
      Utils.safe_popen_read(*git, "add", ".")
      Utils.safe_popen_read(*git, "commit", "--quiet", "-m", "Add formula")
      first_revision
      path.unlink
      Utils.safe_popen_read(*git, "commit", "--quiet", "-am", "Remove formula")
      path.write("second lifetime\n")
      Utils.safe_popen_read(*git, "add", ".")
      Utils.safe_popen_read(*git, "commit", "--quiet", "-m", "Restore formula")
    end

    it "includes an earlier lifetime of a deleted and re-added formula in complete history" do
      revisions = []

      described_class.new(current).rev_list("HEAD", all_history: true) { |rev, _path| revisions << rev }

      expect(revisions).to include(first_revision)
    end
  end

  context "for historical macOS resource branches" do
    let(:versions) do
      current = formula("legacy-macos", url: "https://brew.sh/legacy-macos-2.0.tar.gz")
      described_class.new(current, simulated_target: true)
    end

    it "uses the simulated golden_gate version" do
      allow(versions).to receive(:file_contents_at_revision).and_return(<<~RUBY)
        class LegacyMacos < Formula
          url "https://brew.sh/legacy-macos-1.0.tar.gz"
          resource "helper" do
            if MacOS.version <= :lion
              url "https://brew.sh/helper-1.0.tar.gz"
            else
              url "https://brew.sh/helper-2.0.tar.gz"
            end
          end
        end
      RUBY
      allow(Homebrew::SimulateSystem).to receive(:current_os).and_return(:golden_gate)
      hide_const("MacOS")

      result = versions.formula_at_revision("abc123") { |old| old.resource("helper")&.version&.to_s }

      expect(result).to eq "2.0"
    end
  end

  context "with historical macOS resource branches" do
    let(:versions) do
      current = formula("legacy-macos", url: "https://brew.sh/legacy-macos-2.0.tar.gz")
      described_class.new(current, simulated_target: true)
    end

    it "uses the simulated big_sur version" do
      allow(versions).to receive(:file_contents_at_revision).and_return(<<~RUBY)
        class LegacyMacos < Formula
          url "https://brew.sh/legacy-macos-1.0.tar.gz"
          resource "helper" do
            if MacOS.version < :ventura
              url "https://brew.sh/helper-1.0.tar.gz"
            else
              url "https://brew.sh/helper-2.0.tar.gz"
            end
          end
        end
      RUBY
      allow(Homebrew::SimulateSystem).to receive(:current_os).and_return(:big_sur)
      hide_const("MacOS")

      result = versions.formula_at_revision("abc123") { |old| old.resource("helper")&.version&.to_s }

      expect(result).to eq "1.0"
    end
  end

  context "with historical Linux or retired macOS blocks" do
    let!(:current) { formula("legacy-system", url: "https://brew.sh/legacy-system-2.0.tar.gz") }

    let(:contents) do
      <<~RUBY
        class LegacySystem < Formula
          url "https://brew.sh/legacy-system-1.0.tar.gz"
          on_system :linux, macos: :catalina_or_older do
            resource "helper" do
              url "https://brew.sh/helper-1.0.tar.gz"
            end
          end
        end
      RUBY
    end

    let(:results) do
      [:linux, :golden_gate].map do |target|
        Homebrew::SimulateSystem.with(os: target) do
          versions = described_class.new(current)
          allow(versions).to receive(:file_contents_at_revision).and_return(contents)
          versions.formula_at_revision("abc123") { |old| old.resources.map(&:name) }
        end
      end
    end

    it "preserves the resources" do
      expect(results).to eq [["helper"], []]
    end
  end

  context "with historical Linux queries" do
    let(:current) { formula("legacy-macos", url: "https://brew.sh/legacy-macos-2.0.tar.gz") }

    let(:versions) { described_class.new(current, simulated_target: true) }

    before do
      allow(versions).to receive(:file_contents_at_revision).and_return(<<~RUBY)
        class LegacyMacos < Formula
          url "https://brew.sh/legacy-macos-1.0.tar.gz"
          if MacOS.version <= :lion && MacOS.full_version < :golden_gate && MacOS.version != MacOS.version &&
             !MacOS::Xcode.installed? && MacOS::CLT.version < "11" && MacOS.sdk_path.nil? && !MacOS.sdk_root_needed?
            version "1.1"
          end
        end
      RUBY
      stub_const("MacOS", host_macos)
    end

    it "reports a macOS version older than every release" do
      result = Homebrew::SimulateSystem.with(os: :linux) do
        versions.formula_at_revision("abc123") { |old| old.pkg_version.to_s }
      end

      expect(result).to eq "1.1"
    end
  end

  context "with host-derived macOS queries" do
    let!(:current) { formula("legacy-macos", url: "https://brew.sh/legacy-macos-2.0.tar.gz") }

    let!(:queries) do
      {
        linux:       ["MacOS.languages", "MacOS.prefer_64_bit?", "MacOS.version.to_sym"],
        golden_gate: ["MacOS.full_version", "MacOS::Xcode.version", "MacOS.sdk_path", "MacOS.prefer_64_bit?"],
      }
    end

    let(:results) do
      queries.flat_map do |target, sources|
        sources.map do |source|
          Homebrew::SimulateSystem.with(os: target) do
            versions = described_class.new(current, simulated_target: true)
            allow(versions).to receive(:file_contents_at_revision).and_return(<<~RUBY)
              class LegacyMacos < Formula
                url "https://brew.sh/legacy-macos-1.0.tar.gz"
                version "1.1" if #{source}
              end
            RUBY
            [versions.formula_at_revision("abc123", &:pkg_version), versions.load_error&.class]
          end
        end
      end
    end

    before { stub_const("MacOS", host_macos) }

    it "holds advisory walks" do
      expect(results).to eq Array.new(7) { [nil, FormulaSpecificationError] }
    end
  end

  context "with unknown macOS release symbols or float comparisons in resource branches" do
    let(:results) do
      current = formula("legacy-macos", url: "https://brew.sh/legacy-macos-2.0.tar.gz")
      targets = [:golden_gate, :big_sur, :linux]
      comparisons = ["< :unknown_release", "== :unknown_release", "!= :unknown_release", "< 10.6", "== 10.6"]
      comparisons.flat_map do |comparison|
        contents = <<~RUBY
          class LegacyMacos < Formula
            url "https://brew.sh/legacy-macos-1.0.tar.gz"
            resource "helper" do
              if MacOS.version #{comparison}
                url "https://brew.sh/helper-1.0.tar.gz"
              else
                url "https://brew.sh/helper-2.0.tar.gz"
              end
            end
          end
        RUBY
        targets.map do |target|
          Homebrew::SimulateSystem.with(os: target) do
            versions = described_class.new(current, simulated_target: true)
            allow(versions).to receive(:file_contents_at_revision).and_return(contents)
            result = versions.formula_at_revision("abc123") { |old| old.resource("helper")&.version&.to_s }
            [result, versions.load_error&.class]
          end
        end
      end
    end

    it "holds historical formulae" do
      expect(results).to eq Array.new(15) { [nil, FormulaSpecificationError] }
    end
  end

  context "with retired or_newer and exact on_system conditions" do
    let!(:current) { formula("legacy-system", url: "https://brew.sh/legacy-system-2.0.tar.gz") }

    let(:targets) { [:linux, :golden_gate] }

    let(:results) do
      [:catalina_or_newer, :catalina].flat_map do |macos|
        targets.map do |target|
          Homebrew::SimulateSystem.with(os: target) do
            versions = described_class.new(current)
            allow(versions).to receive(:file_contents_at_revision).and_return(<<~RUBY)
              class LegacySystem < Formula
                url "https://brew.sh/legacy-system-1.0.tar.gz"
                on_system :linux, macos: #{macos.inspect} do
                  resource "helper" do
                    url "https://brew.sh/helper-1.0.tar.gz"
                  end
                end
              end
            RUBY
            versions.formula_at_revision("abc123") { |old| old.resources.map(&:name) }
          end
        end
      end
    end

    it "matches conditions against the simulated target" do
      expect(results).to eq [["helper"], ["helper"], ["helper"], []]
    end
  end

  context "with invalid on_system arguments" do
    let(:results) do
      current = formula("legacy-system", url: "https://brew.sh/legacy-system-2.0.tar.gz")
      targets = [:linux, :golden_gate]
      arguments = [
        [:windows, :catalina_or_older], [:linux, :catalina_or_invalid],
        [:windows, :ventura_or_older], [:linux, :ventura_or_invalid], [:linux, :panther_or_older]
      ]
      arguments.flat_map do |linux, macos|
        contents = <<~RUBY
          class LegacySystem < Formula
            url "https://brew.sh/legacy-system-1.0.tar.gz"
            on_system #{linux.inspect}, macos: #{macos.inspect} do
              resource "helper" do
                url "https://brew.sh/helper-1.0.tar.gz"
              end
            end
          end
        RUBY
        targets.map do |target|
          Homebrew::SimulateSystem.with(os: target) do
            versions = described_class.new(current)
            allow(versions).to receive(:file_contents_at_revision).and_return(contents)
            result = versions.formula_at_revision("abc123") { |old| old.resources.map(&:name) }
            [result, versions.load_error&.class]
          end
        end
      end
    end

    it "holds historical formulae" do
      expect(results).to eq Array.new(10) { [nil, FormulaSpecificationError] }
    end
  end

  it "exposes legacy build option queries only on historical build options" do
    current = formula("legacy-options", url: "https://brew.sh/legacy-options-2.0.tar.gz")
    versions = described_class.new(current)
    allow(versions).to receive(:file_contents_at_revision).and_return(<<~RUBY)
      class LegacyOptions < Formula
        url "https://brew.sh/legacy-options-1.0.tar.gz"
        option "with-helper"
        version "1.1" if build.include? "with-helper"
      end
    RUBY

    result = versions.formula_at_revision("abc123") { |old| old.pkg_version.to_s }

    expect([result, current.build.respond_to?(:include?)]).to eq ["1.0", false]
  end

  context "with historical lifecycle calls without dates or reasons" do
    let!(:current) { formula("legacy-lifecycle", url: "https://brew.sh/legacy-lifecycle-2.0.tar.gz") }

    let(:calls) do
      [
        "deprecate! because: :unmaintained", "disable! because: :unmaintained", "deprecate!",
        'deprecate! date: "2020-01-01"', 'disable! date: "2999-01-01"',
        'deprecate! because: :unmaintained, replacement_formula: "other"'
      ]
    end

    let(:results) do
      calls.map do |call|
        versions = described_class.new(current)
        allow(versions).to receive(:file_contents_at_revision).and_return(<<~RUBY)
          class LegacyLifecycle < Formula
            url "https://brew.sh/legacy-lifecycle-1.0.tar.gz"
            #{call}
          end
        RUBY
        versions.formula_at_revision("abc123") do |old|
          [old.deprecated?, old.deprecation_reason, old.disabled?, old.disable_reason]
        end || versions.load_error&.class
      end
    end

    it "applies the calls immediately" do
      expect(results).to eq [
        [true, :unmaintained, false, nil], [false, nil, true, :unmaintained], [true, nil, false, nil],
        [true, nil, false, nil], [true, nil, false, nil], FormulaSpecificationError
      ]
    end
  end

  it "ignores obsolete bottle prefix and C++ check metadata historically" do
    current = formula("legacy-lifecycle", url: "https://brew.sh/legacy-lifecycle-2.0.tar.gz")
    versions = described_class.new(current)
    allow(versions).to receive(:file_contents_at_revision).and_return(<<~RUBY)
      class LegacyLifecycle < Formula
        url "https://brew.sh/legacy-lifecycle-1.0.tar.gz"
        cxxstdlib_check :skip
        bottle do
          prefix "/usr/local"
        end
      end
    RUBY

    result = versions.formula_at_revision("abc123") { |old| old.pkg_version.to_s }

    expect(result).to eq "1.0"
  end

  it "loads historical test-only resources" do
    current = formula("test-resource", url: "https://brew.sh/test-resource-2.0.tar.gz")
    versions = described_class.new(current)
    allow(versions).to receive(:file_contents_at_revision).and_return(<<~RUBY)
      class TestResource < Formula
        url "https://brew.sh/test-resource-1.0.tar.gz"
        resource "fixture", :test do
          url "https://brew.sh/fixture-1.0.tar.gz"
        end
      end
    RUBY

    result = versions.formula_at_revision("abc123") { |old| old.resources.map(&:name) }

    expect(result).to eq ["fixture"]
  end

  it "preserves dated lifecycle metadata" do
    current = formula("legacy-lifecycle", url: "https://brew.sh/legacy-lifecycle-2.0.tar.gz")
    versions = described_class.new(current)
    allow(versions).to receive(:file_contents_at_revision).and_return(<<~RUBY)
      class LegacyLifecycle < Formula
        url "https://brew.sh/legacy-lifecycle-1.0.tar.gz"
        deprecate! date: "2020-01-01", because: :unmaintained
      end
    RUBY

    result = versions.formula_at_revision("abc123", &:deprecated?)

    expect(result).to be true
  end

  context "without an advisory walk" do
    let!(:current) { formula("legacy-host", url: "https://brew.sh/legacy-host-2.0.tar.gz") }

    it "keeps the host MacOS API" do
      stub_const("MacOS", host_macos)
      versions = described_class.new(current)
      allow(versions).to receive(:file_contents_at_revision).and_return(<<~'RUBY')
        class LegacyHost < Formula
          url "https://brew.sh/legacy-host-1.0.tar.gz"
          sdk = MacOS.sdk_for_formula(nil, nil, check_only_runtime_requirements: true)
          version "#{MacOS.full_version}-#{MacOS::Xcode.version}-#{MacOS.version.to_sym}-#{sdk}"
        end
      RUBY

      result = versions.formula_at_revision("abc123") { |old| old.pkg_version.to_s }

      expect(result).to eq "15.7-16.4-sequoia-runtime"
    end
  end

  context "with advisory loads, failed loads and consumer errors" do
    let(:states) do
      current = formula("legacy-reset", url: "https://brew.sh/legacy-reset-2.0.tar.gz")
      loadable = <<~RUBY
        class LegacyReset < Formula
          url "https://brew.sh/legacy-reset-1.0.tar.gz"
        end
      RUBY
      unloadable = loadable.sub("end", "  uses_From_macos \"zlib\"\nend")
      consumers = [[loadable, ->(_old) { true }], [unloadable, ->(_old) { true }],
                   [loadable, ->(_old) { raise ArgumentError, "consumer failure" }]]
      consumers.map do |contents, consumer|
        versions = described_class.new(current, simulated_target: true)
        allow(versions).to receive(:file_contents_at_revision).and_return(contents)
        begin
          versions.formula_at_revision("abc123", &consumer)
        rescue ArgumentError
          nil
        end
        FormulaVersions::LegacyMacOS.simulated_target
      end
    end

    it "restores the host macOS context" do
      expect(states).to eq [false, false, false]
    end
  end

  context "with successive loads" do
    let!(:current) { formula("legacy-context", url: "https://brew.sh/legacy-context-2.0.tar.gz") }

    let(:contents) do
      <<~'RUBY'
        class LegacyContext < Formula
          url "https://brew.sh/legacy-context-1.0.tar.gz"
          resource "#{MacOS.version.class.name.split("::").last}-#{MacOS.version}" do
            url "https://brew.sh/helper-1.0.tar.gz"
          end
        end
      RUBY
    end

    let(:load) do
      lambda do |target|
        run = lambda do
          versions = described_class.new(current, simulated_target: !target.nil?)
          allow(versions).to receive(:file_contents_at_revision).and_return(contents)
          versions.formula_at_revision("abc123") { |old| old.resources.map(&:name) }
        end
        target ? Homebrew::SimulateSystem.with(os: target, &run) : run.call
      end
    end

    before do
      stub_const("MacOS", host_macos)

      load
    end

    it "switches between host and simulated target answers" do
      # `sequoia` matches the stubbed macOS host and `linux` a Linux host, so
      # `SimulateSystem.simulating?` is false for one advisory load on either.
      targets = [nil, :sequoia, :linux, :golden_gate, nil]
      expected = %w[MacOSVersion-15 LegacyMacOSVersion-15 LegacyMacOSVersion- LegacyMacOSVersion-27 MacOSVersion-15]

      results = [targets, targets.reverse].map { |order| order.flat_map { |target| load.call(target) } }

      expect(results).to eq [expected, expected.reverse]
    end
  end

  it "cannot answer historical `MacOS.version` for a target that is not a macOS release", :aggregate_failures do
    current = formula("legacy-target", url: "https://brew.sh/legacy-target-2.0.tar.gz")
    versions = described_class.new(current, simulated_target: true)

    result = Homebrew::SimulateSystem.with(os: :macos) do
      versions.formula_at_revision("abc123", source: <<~RUBY) { |old| old.version.to_s }
        class LegacyTarget < Formula
          url "https://brew.sh/legacy-target-1.0.tar.gz"
          depends_on "foo" if MacOS.version >= :lion
        end
      RUBY
    end

    expect(result).to be_nil
    expect(versions.load_error).to be_a(FormulaSpecificationError)
      .and have_attributes(message: "historical MacOS.version requires a concrete macOS target")
  end

  context "when historical source asks what `MacOS` responds to" do
    let(:current) { formula("legacy-respond", url: "https://brew.sh/legacy-respond-2.0.tar.gz") }

    let(:source) do
      <<~RUBY
        class LegacyRespond < Formula
          url "https://brew.sh/legacy-respond-1.0.tar.gz"
          resource %w[full_version sdk_for_formula].select { |name| MacOS.respond_to?(name) }.join("+") do
            url "https://brew.sh/helper-1.0.tar.gz"
          end
        end
      RUBY
    end

    def answered(simulated_target:)
      described_class.new(current, simulated_target:)
                     .formula_at_revision("abc123", source:) { |old| old.resources.map(&:name) }
    end

    before { stub_const("MacOS", host_macos) }

    it "answers from the host without a simulated target" do
      expect(answered(simulated_target: false)).to eq ["full_version+sdk_for_formula"]
    end

    it "answers only what Linux answered for a simulated Linux target" do
      result = Homebrew::SimulateSystem.with(os: :linux) { answered(simulated_target: true) }

      expect(result).to eq ["full_version"]
    end
  end

  it "lets a formula's commands print while it is loaded when verbose" do
    allow(Context).to receive(:current).and_return(Context::ContextStruct.new(verbose: true))
    versions = described_class.new(formula("legacy-noisy", url: "https://brew.sh/legacy-noisy-2.0.tar.gz"))

    expect do
      versions.formula_at_revision("abc123", source: <<~RUBY) { |old| old.version.to_s }
        class LegacyNoisy < Formula
          url "https://brew.sh/legacy-noisy-1.0.tar.gz"
          system "/bin/echo", "loaded"
        end
      RUBY
    end.to output("loaded\n").to_stdout_from_any_process
  end

  it "loads ScriptFileFormula metadata without restoring the removed install helper globally" do
    current = formula("legacy-script", url: "https://brew.sh/legacy-script-2.0.tar.gz")
    versions = described_class.new(current)
    allow(versions).to receive(:file_contents_at_revision).and_return(<<~RUBY)
      class LegacyScript < ScriptFileFormula
        url "https://brew.sh/legacy-script-1.0.tar.gz"
      end
    RUBY

    result = versions.formula_at_revision("abc123") { |old| old.pkg_version.to_s }

    expect([result, Object.const_defined?(:ScriptFileFormula)]).to eq ["1.0", false]
  end

  it "loads a historical strict Subversion head without changing the stable source" do
    current = formula("legacy-head", url: "https://brew.sh/legacy-head-2.0.tar.gz")
    versions = described_class.new(current)
    allow(versions).to receive(:file_contents_at_revision).and_return(<<~RUBY)
      class LegacyHead < Formula
        url "https://brew.sh/legacy-head-1.0.tar.gz"
        head "https://svn.example.test/repo", using: StrictSubversionDownloadStrategy
      end
    RUBY

    result = versions.formula_at_revision("abc123") { |old| old.pkg_version.to_s }

    expect(result).to eq "1.0"
  end

  it "continues holding an unknown historical DSL spelling" do
    current = formula("legacy-typo", url: "https://brew.sh/legacy-typo-2.0.tar.gz")
    versions = described_class.new(current)
    allow(versions).to receive(:file_contents_at_revision).and_return(<<~RUBY)
      class LegacyTypo < Formula
        url "https://brew.sh/legacy-typo-1.0.tar.gz"
        uses_From_macos "libxslt"
      end
    RUBY

    result = versions.formula_at_revision("abc123", &:pkg_version)

    expect([result, versions.load_error&.class]).to eq [nil, NoMethodError]
  end

  context "with legacy bottle syntax" do
    let(:digest) { "a" * 64 }

    let(:historical_bottle) do
      current = formula("legacy-bottle", url: "https://brew.sh/legacy-bottle-2.0.tar.gz")
      versions = described_class.new(current)
      contents = <<~RUBY
        # frozen_string_literal: true

        class LegacyBottle < Formula
          desc "legacy".frozen?.to_s
          url "https://brew.sh/legacy-bottle-1.0.tar.gz"

          bottle do
            cellar :any_skip_relocation
            revision 1
            sha256 "#{digest}" => :big_sur
          end
        end
      RUBY
      allow(versions).to receive(:file_contents_at_revision).and_return(contents)
      versions.formula_at_revision("abc123") do |historical|
        tag = Utils::Bottles::Tag.from_symbol(:big_sur)
        tag_spec = historical.bottle_specification.tag_specification_for(tag)
        [historical.bottle_specification.class, historical.desc, historical.pkg_version.to_s,
         tag_spec&.checksum&.hexdigest, tag_spec&.cellar]
      end
    end

    it "loads the historical formula" do
      expect(historical_bottle).to eq [FormulaVersions::LegacyBottleSpecification, "true", "1.0", digest,
                                       :any_skip_relocation]
    end
  end

  context "with historical SHA-1 bottle digests mislabelled as SHA-256" do
    let(:versions) do
      current = formula("mislabelled-bottle", url: "https://brew.sh/mislabelled-bottle-2.0.tar.gz")
      described_class.new(current)
    end

    it "ignores the digests" do
      allow(versions).to receive(:file_contents_at_revision).and_return(<<~RUBY)
        class MislabelledBottle < Formula
          url "https://brew.sh/mislabelled-bottle-1.0.tar.gz"

          bottle do
            sha256 "#{"a" * 40}" => :yosemite
          end
        end
      RUBY

      result = versions.formula_at_revision("abc123") do |historical|
        [historical.pkg_version.to_s, historical.bottle_specification.checksums]
      end

      expect(result).to eq ["1.0", []]
    end
  end

  context "with deprecated install steps" do
    let(:current) { formula("legacy-install-steps", url: "https://brew.sh/legacy-install-steps-2.0.tar.gz") }

    let(:versions) { described_class.new(current) }

    let(:result) do
      versions.formula_at_revision("abc123") do |historical|
        [historical.pkg_version.to_s, historical.resource("helper")&.version&.to_s]
      end
    end

    before do
      ENV["GITHUB_ACTIONS"] = "true"
      ENV.delete("HOMEBREW_TESTS")
      allow(versions).to receive(:file_contents_at_revision).and_return(<<~RUBY)
        class LegacyInstallSteps < Formula
          url "https://brew.sh/legacy-install-steps-1.0.tar.gz"
          post_install_steps do
            gtk_update_icon_cache
          end
          revision 2
          resource "helper" do
            url "https://brew.sh/helper-1.2.tar.gz"
          end
        end
      RUBY
    end

    it "loads deprecated install steps without emitting annotations or losing historical metadata",
       :aggregate_failures do
      expect { result }.not_to output.to_stderr
      expect(result).to eq ["1.0_2", "1.2"]
    end
  end

  context "with a removed devel spec" do
    let(:current) { formula("legacy-devel", url: "https://brew.sh/legacy-devel-2.0.tar.gz") }

    let!(:versions) { described_class.new(current) }

    before do
      contents = <<~RUBY
        class LegacyDevel < Formula
          url "https://brew.sh/legacy-devel-1.0.tar.gz"
          revision 1

          devel do
            url "https://brew.sh/legacy-devel-1.5.tar.gz"
            obsolete_devel_only_stanza
          end
        end
      RUBY
      allow(versions).to receive(:file_contents_at_revision).and_return(contents)
    end

    it "ignores devel and preserves the stable historical build" do
      result = versions.formula_at_revision("abc123") do |historical|
        [historical.stable&.url, historical.pkg_version.to_s]
      end

      expect([result,
              Formula.respond_to?(:devel)]).to eq [["https://brew.sh/legacy-devel-1.0.tar.gz", "1.0_1"], false]
    end
  end

  context "with an invalid revision" do
    let!(:current) { formula("invalid-revision", url: "https://brew.sh/invalid-revision-1.0.tar.gz") }

    it "does not infer an absent path" do
      dir = mktmpdir.to_s
      allow(current.tap!).to receive(:path).and_return(Pathname(dir))
      Utils.safe_popen_read("git", "-C", dir, "init", "--quiet")

      expect { described_class.new(current).path_absent_at_revision?("missing-revision", "Formula/missing.rb") }
        .to raise_error(ErrorDuringExecution)
    end
  end

  context "without changing historical sources or normal resource loading" do
    let(:current) { formula("legacy-checksums", url: "https://brew.sh/legacy-checksums-2.0.tar.gz") }

    let!(:versions) { described_class.new(current) }

    before do
      contents = <<~RUBY
        class LegacyChecksums < Formula
          url "https://brew.sh/legacy-checksums-1.0.tar.gz"
          sha1 "#{"a" * 40}"
          md5 "#{"a" * 32}"
          revision 2

          stable do
            sha1 "#{"a" * 40}"
            md5 "#{"a" * 32}"
            resource "helper" do
              url "https://brew.sh/helper-1.2.tar.gz"
              sha1 "#{"b" * 40}"
              md5 "#{"b" * 32}"
            end
          end

          bottle do
            revision 3
            sha1 "#{"c" * 40}" => :yosemite
            md5 "#{"c" * 32}" => :yosemite
          end
        end
      RUBY
      allow(versions).to receive(:file_contents_at_revision).and_return(contents)
    end

    it "loads legacy checksums" do
      result = versions.formula_at_revision("abc123") do |historical|
        [historical.pkg_version.to_s, historical.stable&.url,
         historical.resource("helper")&.version&.to_s, historical.resource("helper")&.url]
      end

      expect([result, Formula.respond_to?(:sha1), Resource.new.respond_to?(:sha1),
              SoftwareSpec.new.respond_to?(:sha1), BottleSpecification.new.respond_to?(:sha1)]).to eq [
                ["1.0_2", "https://brew.sh/legacy-checksums-1.0.tar.gz", "1.2", "https://brew.sh/helper-1.2.tar.gz"],
                false, false, false, false
              ]
    end
  end

  it "ignores removed service and bottle metadata only in historical formulae" do
    current = formula("legacy-metadata", url: "https://brew.sh/legacy-metadata-2.0.tar.gz")
    versions = described_class.new(current)
    allow(versions).to receive(:file_contents_at_revision).and_return(<<~RUBY)
      class LegacyMetadata < Formula
        url "https://brew.sh/legacy-metadata-1.0.tar.gz"
        bottle :unneeded
        plist_options startup: true
      end
    RUBY

    result = versions.formula_at_revision("abc123") { |historical| historical.pkg_version.to_s }

    expect([result, Formula.respond_to?(:plist_options)]).to eq ["1.0", false]
  end

  context "with legacy checksums" do
    let(:current) { formula("legacy-patches", url: "https://brew.sh/legacy-patches-2.0.tar.gz") }

    let(:versions) { described_class.new(current) }

    let(:result) do
      versions.formula_at_revision("abc123") do |old|
        resource = old.resource("helper")
        raise "Expected historical resource" unless resource

        patch = resource.patches.fetch(0)
        [old.pkg_version.to_s, old.serialized_patches, patch.is_a?(ExternalPatch) && patch.resolves]
      end
    end

    before do
      allow(versions).to receive(:file_contents_at_revision).and_return(<<~RUBY)
        class LegacyPatches < Formula
          url "https://brew.sh/legacy-patches-1.0.tar.gz"
          patch :p0 do
            url "https://brew.sh/patches.tar.gz"
            sha1 "#{"a" * 40}"
            apply "CVE-2024-1234.patch"
          end
          resource "helper" do
            url "https://brew.sh/helper-1.2.tar.gz"
            patch do
              url "https://brew.sh/CVE-2024-5678.patch"
              md5 "#{"b" * 32}"
            end
          end
        end
      RUBY
    end

    it "preserves historical patch URLs, apply paths and advisory references" do
      expect([result, Resource::Patch.new.respond_to?(:sha1)]).to eq [
        ["1.0", [{ "strip" => "p0", "url" => "https://brew.sh/patches.tar.gz", "sha256" => nil,
                    "apply" => ["CVE-2024-1234.patch"],
                    "resolves" => [{ "type" => "security", "id" => "CVE-2024-1234" }] }], ["CVE-2024-5678"]], false
      ]
    end
  end

  context "with a load error" do
    let(:results) { [] }

    before do
      current = formula("broken-history", url: "https://brew.sh/broken-history-2.0.tar.gz")
      versions = described_class.new(current)
      contents = <<~RUBY
        class BrokenHistory < Formula
          url "https://brew.sh/broken-history-1.0.tar.gz"
          unsupported_source_rewrite
        end
      RUBY
      allow(versions).to receive(:file_contents_at_revision)
        .and_return(contents, contents.sub("unsupported_source_rewrite", ""), contents)

      %w[broken valid broken valid].each do |revision|
        value = versions.formula_at_revision(revision) { |old| old.pkg_version.to_s }
        results << [value, versions.load_error&.class, versions.load_error&.message]
      end
    end

    it "retains the original error until a successful or cached load" do
      expect(results).to match [
        [nil, NameError, /unsupported_source_rewrite/], ["1.0", nil, nil],
        [nil, NameError, /unsupported_source_rewrite/], ["1.0", nil, nil]
      ]
    end
  end

  context "without terminating the caller" do
    let(:current) { formula("exiting-history", url: "https://brew.sh/exiting-history-2.0.tar.gz") }

    let(:versions) { described_class.new(current) }

    before do
      allow(versions).to receive(:file_contents_at_revision).and_return(<<~RUBY)
        class ExitingHistory < Formula
          url "https://brew.sh/exiting-history-1.0.tar.gz"
          odie "historical option conflict"
        end
      RUBY
    end

    it "holds a historical formula that calls odie" do
      results = Array.new(2) do
        value = versions.formula_at_revision("abc123") { |old| old.pkg_version.to_s }
        [value, versions.load_error&.class, versions.load_error&.message]
      end

      expect([results, Homebrew.failed?]).to match [
        Array.new(2) { [nil, FormulaSpecificationError, "historical option conflict"] }, false
      ]
    end
  end

  it "does not swallow an exit requested by a caller after a successful historical load" do
    current = formula("caller-exit", url: "https://brew.sh/caller-exit-1.0.tar.gz")
    versions = described_class.new(current)
    allow(Formulary).to receive(:from_contents).and_return(current)
    allow(versions).to receive(:file_contents_at_revision).and_return("")

    expect { versions.formula_at_revision("abc123") { exit 1 } }.to raise_error(SystemExit)
  end

  context "with current bottle syntax" do
    let(:digest) { "b" * 64 }

    let(:historical_bottle) do
      checksum = digest
      current = formula("current-bottle", url: "https://brew.sh/current-bottle-2.0.tar.gz") do
        T.bind(self, T.class_of(Formula))

        bottle { sha256 cellar: :any, big_sur: checksum }
      end
      versions = described_class.new(current)
      contents = <<~RUBY
        class CurrentBottle < Formula
          url "https://brew.sh/current-bottle-2.0.tar.gz"

          bottle do
            sha256 cellar: :any, big_sur: "#{digest}"
          end
        end
      RUBY
      allow(versions).to receive(:file_contents_at_revision).and_return(contents)
      versions.formula_at_revision("abc123") do |historical|
        tag_spec = historical.bottle_specification.tag_specification_for(Utils::Bottles::Tag.from_symbol(:big_sur))
        [historical.bottle_specification.class, tag_spec&.checksum&.hexdigest, tag_spec&.cellar,
         historical.bottle_specification == current.bottle_specification]
      end
    end

    it "loads the historical formula" do
      expect(historical_bottle).to eq [FormulaVersions::LegacyBottleSpecification, digest, :any, true]
    end
  end

  context "with a historical formula" do
    let(:loaded_contents) do
      current = formula("source-lines", url: "https://brew.sh/source-lines-2.0.tar.gz")
      versions = described_class.new(current)
      contents = <<~RUBY
        class SourceLines < Formula
          url "https://brew.sh/source-lines-1.0.tar.gz"
        end
      RUBY
      allow(versions).to receive(:file_contents_at_revision).and_return(contents)
      loaded_contents = T.let("", String)
      allow(Formulary).to receive(:from_contents) do |_name, _path, loaded, **_options|
        loaded_contents = loaded
        current
      end

      versions.formula_at_revision("abc123") { nil }
      loaded_contents
    end

    it "preserves source line numbers" do
      expect(loaded_contents.lines.index { |line| line.include?("class SourceLines") }).to eq 0
    end
  end

  context "with embedded documentation" do
    let!(:versions) do
      current = formula("embedded-docs", url: "https://brew.sh/embedded-docs-2.0.tar.gz")
      described_class.new(current)
    end

    it "loads historical sources" do
      contents = <<~RUBY
        =begin
        Historical documentation.
        =end
        class EmbeddedDocs < Formula
          url "https://brew.sh/embedded-docs-1.0.tar.gz"
        end
      RUBY
      allow(versions).to receive(:file_contents_at_revision).and_return(contents)

      result = versions.formula_at_revision("abc123") { |historical| historical.class.superclass }

      expect(result).to eq described_class.legacy_formula_class
    end
  end

  describe "#formula_at_revision error handling" do
    subject(:versions) { described_class.new(current) }

    let(:current) do
      formula("history-errors", url: "https://brew.sh/history-errors-2.0.tar.gz")
    end

    before do
      allow(versions).to receive(:file_contents_at_revision).and_return("")
    end

    it "skips unexpected standard errors while loading" do
      allow(Formulary).to receive(:from_contents).and_raise("boom")

      expect(versions.formula_at_revision("abc123") { raise "unreachable" }).to be_nil
    end

    it "skips unexpected script errors while loading" do
      allow(Formulary).to receive(:from_contents).and_raise(NotImplementedError, "boom")

      expect(versions.formula_at_revision("abc123") { raise "unreachable" }).to be_nil
    end

    it "does not skip macOS version errors while loading" do
      allow(Formulary).to receive(:from_contents).and_raise(MacOSVersion::Error.new(:unsupported))

      expect { versions.formula_at_revision("abc123") { raise "unreachable" } }
        .to raise_error(MacOSVersion::Error)
    end

    it "does not skip untrusted taps while loading" do
      allow(Formulary).to receive(:from_contents).and_raise(Homebrew::UntrustedTapError, "boom")

      expect { versions.formula_at_revision("abc123") { raise "unreachable" } }
        .to raise_error(Homebrew::UntrustedTapError, "boom")
    end

    it "does not skip disabled formula loading" do
      allow(Homebrew::EnvConfig).to receive(:disable_load_formula?).and_return(true)

      expect { versions.formula_at_revision("abc123") { raise "unreachable" } }
        .to raise_error(RuntimeError, /HOMEBREW_DISABLE_LOAD_FORMULA/)
    end

    it "does not skip errors from the history consumer" do
      allow(Formulary).to receive(:from_contents).and_return(current)

      expect { versions.formula_at_revision("abc123") { raise ArgumentError, "boom" } }
        .to raise_error(ArgumentError, "boom")
    end

    it "does not skip process exits while loading" do
      allow(Formulary).to receive(:from_contents).and_raise(SystemExit, "boom")

      expect { versions.formula_at_revision("abc123") { raise "unreachable" } }
        .to raise_error(SystemExit, "boom")
    end
  end
end
