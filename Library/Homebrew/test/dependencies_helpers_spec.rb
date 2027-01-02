# typed: strict
# frozen_string_literal: true

require "dependencies_helpers"

RSpec.describe DependenciesHelpers do
  # Sorbet only resolves `dependents` below from a constant literal.
  include DependenciesHelpers # rubocop:disable RSpec/DescribedClass

  sig { returns(T::Array[T.any(Formula, Cask::Cask)]) }
  let(:packages) do
    foo = dependent_formula("foo", "foo")

    foo_cask = Cask::CaskLoader.from_content(+<<-RUBY)
      cask "foo_cask" do
      end
    RUBY

    bar = dependent_formula("bar", "bar-url")

    bar_cask = Cask::CaskLoader.from_content(+<<-RUBY)
      cask "bar-cask" do
      end
    RUBY
    [foo, foo_cask, bar, bar_cask]
  end

  describe "#recursive_dep_includes" do
    sig { returns(Formula) }
    subject(:foo) do
      formula "foo" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        depends_on "bar" => :test
      end
    end

    sig { returns(Formula) }
    let(:baz) do
      formula "baz" do
        T.bind(self, T.class_of(Formula))
        url "baz-1.0"
        depends_on "foo"
      end
    end

    before do
      bar = formula("bar", url: "bar-1.0")
      foo

      baz

      [bar, foo].each { |f| stub_formula_loader(f) }
    end

    specify "keeps direct test dependencies after expanding a dependent" do
      includes = [:required?, :recommended?, :test?]
      recursive_dep_includes(baz, includes, [])

      expect(recursive_dep_includes(foo, includes, []).map(&:name)).to eq(["bar"])
    end
  end

  sig { params(name: String, test_url: String).returns(Formula) }
  def dependent_formula(name, test_url)
    formula(name, url: test_url) do
      T.bind(self, T.class_of(Formula))
      version "1.0"
    end
  end

  describe "#recursive_req_includes" do
    sig { returns(Formula) }
    subject(:foo) do
      formula "foo" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        depends_on "bar"
        depends_on arch: :arm64
        depends_on xcode: :build
      end
    end

    before do
      stub_formula_loader(formula("bar") do
        T.bind(self, T.class_of(Formula))
        url "bar-1.0"
        depends_on :xcode
      end)
    end

    it "only includes the wanted requirements of a formula and its dependencies that are not ignored",
       :aggregate_failures do
      runtime = [ArchRequirement.new([:arm64]), XcodeRequirement.new]

      expect(recursive_req_includes(foo, [:required?], []).to_a).to match_array(runtime)
      expect(recursive_req_includes(foo, [:required?, :build?], []).to_a)
        .to contain_exactly(*runtime, XcodeRequirement.new([:build]))
      expect(recursive_req_includes(foo, [:required?, :build?], [:build?]).to_a).to match_array(runtime)
    end
  end

  describe "#select_includes" do
    it "selects the wanted dependencies that are not ignored" do
      deps = [Dependency.new("required"), Dependency.new("recommended", [:recommended]),
              Dependency.new("build", [:build]), Dependency.new("optional", [:optional])]

      expect(select_includes(deps, [:recommended?], [:required?, :recommended?, :optional?]).map(&:name))
        .to eq(%w[required optional])
    end
  end

  it "does not support kegs as dependents" do
    keg_path = HOMEBREW_CELLAR/"foo/1.0"
    keg_path.mkpath

    expect { dependents([Keg.new(keg_path)]) }.to raise_error(TypeError, "Unsupported type: Keg")
  end

  specify "#dependents" do
    methods = [
      :name,
      :full_name,
      :runtime_dependencies,
      :deps,
      :requirements,
      :recursive_dependencies,
      :recursive_requirements,
      :any_version_installed?,
    ]
    expect(dependents(packages)).to all(respond_to(*methods))
  end
end
