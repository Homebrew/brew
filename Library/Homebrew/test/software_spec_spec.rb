# typed: true
# frozen_string_literal: true

require "software_spec"

RSpec.describe SoftwareSpec do
  sig { returns(SoftwareSpec) }
  subject(:spec) { described_class.new }

  let(:owner) { instance_double(Formula, name: "some_name", full_name: "some_name", tap: "homebrew/core") }

  alias_matcher :have_defined_resource, :be_resource_defined
  alias_matcher :have_defined_option, :be_option_defined

  describe "#resource" do
    it "defines a test-only resource" do
      spec.resource("fixture", :test) do
        T.bind(self, Resource)
        url "https://brew.sh/fixture-1.0.tar.gz"
      end

      expect(spec.resource("fixture")).to be_test
    end

    it "does not mark ordinary resources as test-only" do
      spec.resource("foo") do
        T.bind(self, Resource)
        url "foo-1.0"
      end

      expect(spec.resource("foo")).not_to be_test
    end

    it "rejects unknown resource types" do
      expect do
        spec.resource("fixture", :unknown) do
          T.bind(self, Resource)
          url "fixture-1.0"
        end
      end.to raise_error(ArgumentError, "Unknown resource type: :unknown")
    end

    it "defines a resource" do
      spec.resource("foo") do
        T.bind(self, Resource)
        url "foo-1.0"
      end
      expect(spec).to have_defined_resource("foo")
    end

    it "sets itself to be the resource's owner" do
      spec.resource("foo") do
        T.bind(self, Resource)
        url "foo-1.0"
      end
      spec.owner = owner
      spec.resources.each_value do |r|
        expect(r.owner).to eq(spec)
      end
    end

    it "receives the owner's version if it has no own version" do
      spec.url("foo-42")
      spec.resource("bar") do
        T.bind(self, Resource)
        url "bar"
      end
      spec.owner = owner

      expect(spec.resource("bar")&.version).to eq("42")
    end

    it "raises an error when duplicate resources are defined" do
      spec.resource("foo") do
        T.bind(self, Resource)
        url "foo-1.0"
      end
      expect do
        spec.resource("foo") do
          T.bind(self, Resource)
          url "foo-1.0"
        end
      end.to raise_error(DuplicateResourceError)
    end

    it "raises an error when accessing missing resources" do
      spec.owner = owner
      expect do
        spec.resource("foo")
      end.to raise_error(ResourceMissingError)
    end
  end

  describe "#owner" do
    it "sets the owner" do
      spec.owner = owner
      expect(spec.owner).to eq(owner)
    end

    it "sets the name" do
      spec.owner = owner
      expect(spec.name).to eq(owner.name)
    end
  end

  describe "#option" do
    it "defines an option" do
      spec.option("foo")
      expect(spec).to have_defined_option("foo")
    end

    it "raises an error when it begins with dashes" do
      expect do
        spec.option("--foo")
      end.to raise_error(ArgumentError)
    end

    it "raises an error when name is empty" do
      expect do
        spec.option("")
      end.to raise_error(ArgumentError)
    end

    it "supports options with descriptions" do
      spec.option("bar", "description")
      expect(spec.options.first&.description).to eq("description")
    end

    it "defaults to an empty string when no description is given" do
      spec.option("foo")
      expect(spec.options.first&.description).to eq("")
    end
  end

  describe "#deprecated_option" do
    it "allows specifying deprecated options", :aggregate_failures do
      spec.deprecated_option("foo" => "bar")
      expect(spec.deprecated_options).not_to be_empty
      expect(spec.deprecated_options.first&.old).to eq("foo")
      expect(spec.deprecated_options.first&.current).to eq("bar")
    end

    it "allows specifying deprecated options as a Hash from an Array/String to an Array/String" do
      spec.deprecated_option(["foo1", "foo2"] => "bar1", "foo3" => ["bar2", "bar3"])
      expect(spec.deprecated_options).to include(
        DeprecatedOption.new("foo1", "bar1"),
        DeprecatedOption.new("foo2", "bar1"),
        DeprecatedOption.new("foo3", "bar2"),
        DeprecatedOption.new("foo3", "bar3"),
      )
    end

    it "raises an error when empty" do
      expect do
        spec.deprecated_option({})
      end.to raise_error(ArgumentError)
    end

    it "replaces a deprecated flag the spec was built with by the current one", :aggregate_failures do
      built_spec = described_class.new(flags: ["--with-foo"])
      built_spec.option("with-bar")
      built_spec.deprecated_option("with-foo" => "with-bar")

      expect(built_spec.deprecated_flags).to eq([DeprecatedOption.new("with-foo", "with-bar")])
      expect(built_spec.build.used_options.as_flags).to eq(["--with-bar"])
    end
  end

  describe "#depends_on" do
    it "allows specifying dependencies" do
      spec.depends_on("foo")
      expect(spec.deps.first&.name).to eq("foo")
    end

    it "allows specifying requirements with keyword syntax" do
      spec.depends_on macos: :sonoma
      expect(spec.requirements.first).to eq(MacOSRequirement.new([:sonoma]))
    end

    it "allows specifying optional dependencies" do
      spec.depends_on "foo" => :optional
      expect(spec).to have_defined_option("with-foo")
    end

    it "allows specifying recommended dependencies" do
      spec.depends_on "bar" => :recommended
      expect(spec).to have_defined_option("without-bar")
    end
  end

  context "with dependencies that have dependencies and requirements of their own" do
    before do
      foo = formula("foo") do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        depends_on "bar"
        depends_on "baz"
        depends_on arch: :arm64
      end
      [foo, formula("bar", url: "bar-1.0"), formula("baz", url: "baz-1.0")].each { stub_formula_loader(it) }
      unavailable = TapFormulaUnavailableError.new(Tap.fetch("user", "missing"), "qux")
      allow(Formulary).to receive(:loader_for).with("user/missing/qux", any_args).and_raise(unavailable)
      ["foo", "baz", "user/missing/qux", { macos: :sonoma }].each { spec.depends_on(it) }
    end

    specify "#recursive_dependencies adds them once and skips those from unavailable taps" do
      expect(spec.recursive_dependencies.map(&:name)).to eq(%w[foo baz bar])
    end

    specify "#recursive_requirements adds their requirements to its own" do
      expect(spec.recursive_requirements.to_a)
        .to contain_exactly(MacOSRequirement.new([:sonoma]), have_attributes(class: ArchRequirement, arch: :arm64))
    end
  end

  describe "#uses_from_macos when simulating Linux" do
    around do |example|
      Homebrew::SimulateSystem.with(os: :linux) do
        example.run
      end
    end

    context "with dependencies" do
      before { spec.uses_from_macos("foo") }

      it "allows specifying dependencies", :aggregate_failures do
        expect(spec.declared_deps).not_to be_empty
        expect(spec.deps).not_to be_empty
        expect(spec.deps.first&.name).to eq("foo")
        expect(spec.deps.first).to be_uses_from_macos
        expect(spec.deps.first).not_to be_use_macos_install
      end
    end

    it "works with tags", :aggregate_failures do
      spec.uses_from_macos("foo" => :build)
      expect([spec.declared_deps, spec.deps]).to all(satisfy { |deps| !deps.empty? })
      expect(spec.deps.first).to have_attributes(name: "foo", tags: include(:build))
      expect(spec.deps.first).to be_uses_from_macos
      expect(spec.deps.first).not_to be_use_macos_install
    end

    it "handles dependencies when simulating generic macOS", :aggregate_failures do
      Homebrew::SimulateSystem.with(os: :macos) do
        spec.uses_from_macos("foo")
        expect(spec.deps).to be_empty
        expect(spec.declared_deps.first).to have_attributes({
          name: "foo", tags: be_empty, uses_from_macos?: true, use_macos_install?: true
        })
      end
    end

    it "handles dependencies with tags when simulating generic macOS", :aggregate_failures do
      Homebrew::SimulateSystem.with(os: :macos) do
        spec.uses_from_macos("foo" => :build)
        expect(spec.deps).to be_empty
        expect(spec.declared_deps.first).to have_attributes({
          name: "foo", tags: include(:build), uses_from_macos?: true, use_macos_install?: true
        })
      end
    end

    it "ignores OS version specifications", :aggregate_failures do
      spec.uses_from_macos("foo", since: :sequoia)
      spec.uses_from_macos("bar" => :build, :since => :sequoia)
      expect([spec.deps.count, spec.declared_deps.count]).to eq([2, 2])
      expect(spec.deps.first).to have_attributes(name: "foo", uses_from_macos?: true, use_macos_install?: false)
      expect(spec.deps.to_a.last).to have_attributes({
        name: "bar", tags: include(:build), uses_from_macos?: true, use_macos_install?: false
      })
    end
  end

  describe "#uses_from_macos when simulating Sonoma" do
    around do |example|
      Homebrew::SimulateSystem.with(os: :sonoma) do
        example.run
      end
    end

    it "adds a macOS dependency if the OS version meets requirements", :aggregate_failures do
      spec.uses_from_macos("foo", since: :sonoma)

      expect(spec.deps).to be_empty
      expect(spec.declared_deps).not_to be_empty
      expect(spec.declared_deps.first).to be_uses_from_macos
      expect(spec.declared_deps.first).to be_use_macos_install
    end

    context "with an OS version below the minimum" do
      before { spec.uses_from_macos("foo", since: :sequoia) }

      it "adds a macOS dependency", :aggregate_failures do
        expect(spec.declared_deps).not_to be_empty
        expect(spec.deps).not_to be_empty
        expect(spec.deps.first&.name).to eq("foo")
        expect(spec.deps.first).to be_uses_from_macos
        expect(spec.deps.first).not_to be_use_macos_install
      end
    end

    it "works with tags", :aggregate_failures do
      spec.uses_from_macos("foo" => :build, :since => :sequoia)
      expect(spec.declared_deps).not_to be_empty
      expect(spec.deps).not_to be_empty
      expect(spec.deps.first).to have_attributes({
        name: "foo", tags: include(:build), uses_from_macos?: true, use_macos_install?: false
      })
    end

    context "with no minimum OS version" do
      before do
        spec.uses_from_macos("foo")
        spec.uses_from_macos("bar" => :build)
      end

      it "only adds declared dependencies", :aggregate_failures do
        expect(spec.deps).to be_empty
        expect(spec.declared_deps).not_to be_empty
        expect(spec.declared_deps.first).to have_attributes({
          name: "foo", uses_from_macos?: true, use_macos_install?: true
        })
        expect(spec.declared_deps.to_a.last).to have_attributes({
          name: "bar", tags: include(:build), uses_from_macos?: true, use_macos_install?: true
        })
      end
    end

    it "treats invalid OS versions as macOS-provided dependencies" do
      spec.uses_from_macos("foo", since: :bar)

      expect([spec.deps, spec.declared_deps.first]).to match([be_empty, be_use_macos_install])
    end
  end

  specify "explicit options override defaupt depends_on option description" do
    spec.option("with-foo", "blah")
    spec.depends_on("foo" => :optional)
    expect(spec.options.first&.description).to eq("blah")
  end

  describe "#patch" do
    it "adds a patch" do
      spec.patch(:p1, :DATA)
      expect([spec.patches.count, spec.patches.first&.strip]).to eq([1, :p1])
    end

    it "doesn't add a patch with no url" do
      spec.patch do
        T.bind(self, Resource::Patch)
        sha256 "7852a7a365f518b12a1afd763a6a80ece88ac7aeea3c9023aa6c1fe46ac5a1ae"
      end
      expect(spec.patches.empty?).to be true
    end
  end
end
