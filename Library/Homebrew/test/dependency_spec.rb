# typed: true
# frozen_string_literal: true

require "dependency"

RSpec.describe Dependency do
  alias_matcher :be_a_build_dependency, :be_build

  describe "::new" do
    it "accepts a single tag" do
      dep = described_class.new("foo", %w[bar])
      expect(dep.tags).to eq(%w[bar])
    end

    it "accepts multiple tags" do
      dep = described_class.new("foo", %w[bar baz])
      expect(dep.tags.sort).to eq(%w[bar baz].sort)
    end

    it "preserves symbol tags" do
      dep = described_class.new("foo", [:build])
      expect(dep.tags).to eq([:build])
    end

    it "accepts symbol and string tags" do
      dep = described_class.new("foo", [:build, "bar"])
      expect(dep.tags).to eq([:build, "bar"])
    end
  end

  describe "::merge_repeats" do
    it "merges duplicate dependencies", :aggregate_failures do
      dep = described_class.new("foo", [:build])
      dep2 = described_class.new("foo", ["bar"])
      dep3 = described_class.new("xyz", ["abc"])
      merged = described_class.merge_repeats([dep, dep2, dep3])
      expect(merged.count).to eq(2)
      expect(merged.first).to be_a described_class
      expect(merged.to_h { |d| [d.name, d.tags] }).to eq("foo" => ["bar"], "xyz" => ["abc"])
    end

    test_each([
      [[], [:recommended], true],
      [[], [:optional], true],
      [[:recommended], [:optional], false],
    ]) do |first, second, required|
      it "merges necessity tags #{first} and #{second}" do
        deps = [first, second].map { |tags| described_class.new("foo", tags) }

        expect(described_class.merge_repeats(deps))
          .to contain_exactly(have_attributes(required?: required, recommended?: !required, optional?: false))
      end
    end

    it "merges temporality tags", :aggregate_failures do
      normal_dep = described_class.new("foo")
      build_dep = described_class.new("foo", [:build])

      deps = described_class.merge_repeats([normal_dep, build_dep])
      expect(deps.count).to eq(1)
      expect(deps.first).not_to be_a_build_dependency
    end
  end

  describe "equality" do
    subject(:dep) { described_class.new("foo") }

    it "matches a dependency with the same name" do
      other = described_class.new("foo")
      expect(dep).to eq(other).and eql(other)
    end

    it "distinguishes names", :aggregate_failures do
      other = described_class.new("bar")
      expect(dep).not_to eq(other)
      expect(dep).not_to eql(other)
    end

    it "distinguishes tags", :aggregate_failures do
      build = described_class.new("foo", [:build])
      expect(dep).not_to eq(build)
      expect(dep).not_to eql(build)
    end

    it "differs from an object that is not a dependency" do
      expect(dep).not_to eq(dep.name)
    end

    it "distinguishes macOS bounds", :aggregate_failures do
      uses_from_macos_ventura = UsesFromMacOSDependency.new("foo", [], bounds: { since: :ventura })
      uses_from_macos_sonoma = UsesFromMacOSDependency.new("foo", [], bounds: { since: :sonoma })
      expect(uses_from_macos_ventura).not_to eq(uses_from_macos_sonoma)
      expect(uses_from_macos_ventura).not_to eql(uses_from_macos_sonoma)
    end
  end

  describe "#tap" do
    it "returns a tap passed a fully-qualified name" do
      dependency = described_class.new("foo/bar/dog")
      expect(dependency.tap).to eq(Tap.fetch("foo", "bar"))
    end

    it "returns no tap passed a simple name" do
      dependency = described_class.new("dog")
      expect(dependency.tap).to be_nil
    end
  end

  describe "opt paths" do
    it "uses the declared dependency name without its tap" do
      dependency = described_class.new("user/tap/openssl@4")
      opt = HOMEBREW_PREFIX/"opt/openssl@4"

      expect([dependency.opt_prefix, dependency.opt_bin, dependency.opt_lib, dependency.opt_include,
              dependency.opt_libexec]).to eq([opt, opt/"bin", opt/"lib", opt/"include", opt/"libexec"])
    end
  end

  describe "#formula_name?" do
    it "only accepts bare or tap-qualified formula names" do
      names = ["foo", "foo@1.2", "foo-bar+baz", "homebrew/core/foo", "user/repo/foo", ".", "..", "foo.rb",
               "user/repo/foo.rb", "foo--1.0.arm64_sequoia.bottle.tar.gz", "foo\n", "user/repo/foo\n",
               "/Cellar/foo/1.0/bar.rb", "../foo", "user/../foo", "file:///foo.rb"]
      expect(names.select { |name| described_class.new(name).formula_name? })
        .to eq(["foo", "foo@1.2", "foo-bar+baz", "homebrew/core/foo", "user/repo/foo"])
    end
  end

  describe "a formula file named by its path" do
    subject(:dependency) { described_class.new(formula_file.to_s) }

    let(:formula_file) { HOMEBREW_CELLAR/"foo/1.0/libexec/bar.rb" }
    let(:loaded) { formula_file.dirname/"loaded" }

    before do
      formula_file.dirname.mkpath
      formula_file.write "File.write(#{loaded.to_s.inspect}, \"\")\n"
    end

    specify "#installed? does not load it" do
      dependency.installed?
      expect(loaded).not_to exist
    end

    specify "#to_formula does not load it" do
      begin
        dependency.to_formula
      rescue FormulaUnavailableError
        nil
      end
      expect(loaded).not_to exist
    end
  end

  specify "#option_names" do
    dependency = described_class.new("foo/bar/dog")
    expect(dependency.option_names).to eq(%w[dog])
  end

  describe "with no_linkage tag" do
    it "marks dependency as no_linkage", :aggregate_failures do
      dep = described_class.new("foo", [:no_linkage])
      expect(dep).to be_no_linkage
      expect(dep).to be_required
      expect(dep).not_to be_build
      expect(dep).not_to be_test
    end
  end

  describe "Dependency#installed? with bottle_os_version" do
    subject(:dependency) { described_class.new("foo") }

    it "accepts macOS bottle_os_version parameter" do
      expect { dependency.installed?(bottle_os_version: "macOS 14") }.not_to raise_error
    end

    it "accepts Ubuntu bottle_os_version parameter" do
      expect { dependency.installed?(bottle_os_version: "Ubuntu 22.04") }.not_to raise_error
    end
  end

  describe "Dependency#installed? with minimum_compatibility_version" do
    subject(:dependency) { described_class.new("foo") }

    let(:keg) { instance_double(Keg, name: "foo") }

    before do
      allow(dependency).to receive(:to_installed_formula).and_return(
        instance_double(Formula, opt_prefix: instance_double(Pathname, exist?: true),
                                 latest_version_installed?: false, any_installed_keg: keg,
                                 possible_names: ["foo"], compatibility_version: 1),
      )
      allow(Tab).to receive(:for_keg).with(keg).and_return(
        instance_double(Tab, source: { "versions" => { "compatibility_version" => 1 } }),
      )
    end

    it "is true for an outdated keg with a matching compatibility_version" do
      expect(dependency.installed?(minimum_compatibility_version: 1)).to be(true)
    end

    it "is false for an outdated keg with a different compatibility_version" do
      expect(dependency.installed?(minimum_compatibility_version: 2)).to be(false)
    end
  end

  describe "#formula_loaders" do
    it "returns every loader for a formula found in multiple taps" do
      loaders = %w[user/one user/two].map do |tap|
        instance_double(Formulary::FormulaLoader, name: "foo", tap: Tap.fetch(tap))
      end
      allow(Formulary).to receive(:loader_for).with("foo", warn: false)
                                              .and_raise(TapFormulaAmbiguityError.new("foo", loaders))

      expect(described_class.new("foo").formula_loaders).to eq(loaders)
    end
  end

  describe "#installed? with minimum_version and an outdated keg" do
    subject(:dependency) { described_class.new("testball") }

    let(:revision) { 0 }
    # Sorbet resolves the `formula` helper to the subject of `dependency_expansion_spec.rb`.
    let(:testball) do
      formula_revision = revision
      Class.new(Formula) do
        url "https://brew.sh/testball-1.0.tgz"
        revision formula_revision
      end.new("testball", CoreTap.instance.new_formula_path("testball"), :stable)
    end

    before do
      stub_formula_loader(testball)
      outdated_keg = HOMEBREW_CELLAR/"testball/0.9"
      (outdated_keg/"bin").mkpath
      testball.opt_prefix.dirname.mkpath
      FileUtils.ln_s outdated_keg, testball.opt_prefix
    end

    it "is true for a keg newer than the minimum version" do
      expect(dependency.installed?(minimum_version: Version.new("0.8"))).to be(true)
    end

    it "is false for a keg older than the minimum version" do
      expect(dependency.installed?(minimum_version: Version.new("1.0"))).to be(false)
    end

    it "is true for a keg at the minimum version when the formula has no revision" do
      expect(dependency.installed?(minimum_version: Version.new("0.9"))).to be(true)
    end

    context "when the formula has a revision" do
      let(:revision) { 1 }

      it "is false for a keg at the minimum version" do
        expect(dependency.installed?(minimum_version: Version.new("0.9"))).to be(false)
      end
    end
  end

  describe "Dependency#satisfied? with bottle_os_version" do
    subject(:dependency) { described_class.new("foo") }

    it "accepts bottle_os_version parameter" do
      expect { dependency.satisfied?(bottle_os_version: "macOS 14") }.not_to raise_error
    end

    it "accepts Ubuntu bottle_os_version parameter" do
      expect { dependency.installed?(bottle_os_version: "Ubuntu 22.04") }.not_to raise_error
    end
  end

  describe "UsesFromMacOSDependency#installed? with bottle_os_version" do
    subject(:uses_from_macos) { UsesFromMacOSDependency.new("foo", bounds: { since: :sonoma }) }

    it "accepts macOS bottle_os_version parameter" do
      expect { uses_from_macos.installed?(bottle_os_version: "macOS 14") }.not_to raise_error
    end

    it "accepts Ubuntu bottle_os_version parameter" do
      expect { uses_from_macos.installed?(bottle_os_version: "Ubuntu 22.04") }.not_to raise_error
    end
  end
end
