# typed: true
# frozen_string_literal: true

require "extend/ENV"
require "requirement"

RSpec.describe Requirement do
  alias_matcher :be_a_build_requirement, :be_a_build

  subject(:requirement) { klass.new }

  let(:klass) { Class.new(described_class) }

  describe "base class" do
    it "raises an error when instantiated" do
      expect { described_class.new }
        .to raise_error(RuntimeError, "Requirement is declared as abstract; it cannot be instantiated")
    end
  end

  describe "#tags" do
    subject(:req) { klass.new(tags) }

    let(:tags) { [] }

    context "with a single tag" do
      let(:tags) { ["bar"] }

      it(:tags) { expect(req.tags).to eq(tags) }
    end

    context "with multiple tags" do
      let(:tags) { ["bar", "baz"] }

      it(:tags) { expect(req.tags).to eq(tags) }
    end

    context "with symbol tags" do
      let(:tags) { [:build] }

      it(:tags) { expect(req.tags).to eq(tags) }
    end

    context "with symbol and string tags" do
      let(:tags) { [:build, "bar"] }

      it(:tags) { expect(req.tags).to eq(tags) }
    end
  end

  describe "#platform_supported?" do
    it "is true when a requirement doesn't depend on the platform" do
      expect(requirement.platform_supported?(Utils::Bottles::Tag.from_symbol(:arm64_linux))).to be(true)
    end
  end

  describe "#message" do
    before { stub_const("FooRequirement", klass) }

    it "only names the unsatisfied requirement without a cask or download" do
      expect(requirement.message).to eq("FooRequirement unsatisfied!\n")
    end

    context "with a cask and a download" do
      let(:klass) do
        Class.new(described_class) do
          T.bind(self, T.class_of(Requirement))
          cask "foo-cask"
          download "https://brew.sh/foo"
        end
      end

      it "explains how to get what is missing" do
        expect(requirement.message).to eq <<~EOS
          FooRequirement unsatisfied!
          You can install the necessary cask with:
            brew install --cask foo-cask
          You can download from:
            https://brew.sh/foo
        EOS
      end
    end
  end

  describe "#env" do
    let(:klass) do
      Class.new(described_class) do
        T.bind(self, T.class_of(Requirement))
        env :std
      end
    end

    it "uses the standard build environment only when the class asks for it", :aggregate_failures do
      expect(requirement.env).to be_std
      expect(Class.new(described_class).new.env).not_to be_std
    end
  end

  describe "#display_s" do
    it "capitalises the name" do
      stub_const("FooRequirement", klass)

      expect(requirement.display_s).to eq("Foo")
    end
  end

  describe "#mktemp" do
    it "runs the block in a temporary directory named after the requirement", :aggregate_failures do
      stub_const("FooRequirement", klass)
      staging_directories = []

      requirement.mktemp { staging_directories << Pathname.pwd }

      expect(staging_directories.map { |directory| directory.basename.to_s }).to contain_exactly(start_with("foo-"))
      expect(staging_directories).to all(not_to_exist)
    end
  end

  describe "#satisfied_result_parent" do
    let(:klass) do
      Class.new(described_class) do
        T.bind(self, T.class_of(Requirement))
        satisfy(build_env: false) { HOMEBREW_CELLAR/"foo/1.0/bin/foo" }
      end
    end

    it "uses the opt directory for an executable found in the Cellar" do
      requirement.satisfied?

      expect(requirement.satisfied_result_parent).to eq(HOMEBREW_PREFIX/"opt/foo/bin")
    end
  end

  describe "::expand" do
    let(:f) do
      requirement_class = klass
      formula("foo") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/foo-1.0.tgz"
        depends_on requirement_class
      end
    end

    it "returns a copy of the cached expansion for the same cache key", :aggregate_failures do
      expect(f).to receive(:recursive_dependencies).once.and_call_original
      first = described_class.expand(f, cache_key: "requirement_spec")

      second = described_class.expand(f, cache_key: "requirement_spec")

      expect(second.to_a).to eq([requirement])
      expect(second).not_to be(first)
    end
  end

  describe "#fatal?" do
    describe "#fatal true is specified" do
      let(:klass) do
        Class.new(described_class) do
          T.bind(self, T.class_of(Requirement))
          fatal true
        end
      end

      it { is_expected.to be_fatal }
    end

    describe "#fatal is omitted" do
      it { is_expected.not_to be_fatal }
    end
  end

  describe "#satisfied?" do
    describe "#satisfy with block and build_env returns true" do
      let(:klass) do
        Class.new(described_class) do
          satisfy(build_env: false) do
            true
          end
        end
      end

      it { is_expected.to be_satisfied }
    end

    describe "#satisfy with block and build_env returns false" do
      let(:klass) do
        Class.new(described_class) do
          satisfy(build_env: false) do
            false
          end
        end
      end

      it { is_expected.not_to be_satisfied }
    end

    describe "#satisfy returns true" do
      let(:klass) do
        Class.new(described_class) do
          satisfy true
        end
      end

      it { is_expected.to be_satisfied }
    end

    describe "#satisfy returns false" do
      let(:klass) do
        Class.new(described_class) do
          satisfy false
        end
      end

      it { is_expected.not_to be_satisfied }
    end

    describe "#satisfy with block returning true and without :build_env" do
      let(:klass) do
        Class.new(described_class) do
          satisfy do
            true
          end
        end
      end

      it "sets up build environment" do
        expect(ENV).to receive(:with_build_environment).and_call_original
        requirement.satisfied?
      end
    end

    describe "#satisfy with block returning true and :build_env set to false" do
      let(:klass) do
        Class.new(described_class) do
          satisfy(build_env: false) do
            true
          end
        end
      end

      it "skips setting up build environment" do
        expect(ENV).not_to receive(:with_build_environment)
        requirement.satisfied?
      end
    end

    describe "#satisfy with block returning path and without :build_env" do
      let(:klass) do
        Class.new(described_class) do
          satisfy do
            Pathname.new("/foo/bar/baz")
          end
        end
      end

      it "infers path from #satisfy result" do
        without_partial_double_verification do
          expect(ENV).to receive(:prepend_path).with("PATH", Pathname.new("/foo/bar"))
        end
        requirement.satisfied?
        requirement.modify_build_environment
      end
    end

    describe "#satisfy with block returning path under HOMEBREW_PREFIX/bin" do
      let(:klass) do
        Class.new(described_class) do
          satisfy do
            HOMEBREW_PREFIX/"bin/foo"
          end
        end
      end

      it "does not prepend the parent to PATH" do
        without_partial_double_verification do
          expect(ENV).not_to receive(:prepend_path)
        end
        requirement.satisfied?
        requirement.modify_build_environment
      end
    end

    describe "#satisfy with block returning path under HOMEBREW_PREFIX/sbin" do
      let(:klass) do
        Class.new(described_class) do
          satisfy do
            HOMEBREW_PREFIX/"sbin/foo"
          end
        end
      end

      it "does not prepend the parent to PATH" do
        without_partial_double_verification do
          expect(ENV).not_to receive(:prepend_path)
        end
        requirement.satisfied?
        requirement.modify_build_environment
      end
    end

    describe "#satisfy with block calling #which and :build_env set to false" do
      let(:klass) do
        Class.new(described_class) do
          satisfy(build_env: false) do
            which("sh")
          end
        end
      end

      it "does not raise an error" do
        expect { requirement.satisfied? }.not_to raise_error
      end
    end
  end

  describe "#build?" do
    context "when the :build tag is specified" do
      subject { klass.new([:build]) }

      it { is_expected.to be_a_build_requirement }
    end

    describe "#build omitted" do
      it { is_expected.not_to be_a_build_requirement }
    end
  end

  describe "#name and #option_names" do
    let(:const) { :FooRequirement }
    # The stubbed requirement class is resolved by name at runtime.
    # rubocop:disable Sorbet/ConstantsFromStrings
    let(:klass) { self.class.const_get(const) }
    # rubocop:enable Sorbet/ConstantsFromStrings

    before do
      stub_const const.to_s, Class.new(described_class)
    end

    it(:name) { expect(requirement.name).to eq("foo") }
    it(:option_names) { expect(requirement.option_names).to eq(["foo"]) }
  end

  describe "#modify_build_environment" do
    context "without env proc" do
      let(:klass) { Class.new(described_class) }

      it "returns nil" do
        expect { requirement.modify_build_environment }.not_to raise_error
      end
    end

    context "with an env block" do
      let(:klass) do
        Class.new(described_class) do
          T.bind(self, T.class_of(Requirement))
          env do
            T.bind(self, Requirement)
            ENV["HOMEBREW_TEST_REQUIREMENT_TAGS"] = tags.join(",")
          end
        end
      end

      it "evaluates the block as the requirement" do
        klass.new(["foo", "bar"]).modify_build_environment

        expect(ENV.fetch("HOMEBREW_TEST_REQUIREMENT_TAGS")).to eq("foo,bar")
      end
    end
  end

  describe "#eql? and #==" do
    subject(:requirement) { klass.new }

    it "returns true if the names and tags are equal" do
      other = klass.new

      expect(requirement).to eql(other).and eq(other)
    end

    it "returns false if names differ", :aggregate_failures do
      other = klass.new
      allow(other).to receive(:name).and_return("foo")
      expect(requirement).not_to eql(other)
      expect(requirement).not_to eq(other)
    end

    it "returns false if tags differ", :aggregate_failures do
      other = klass.new([:optional])

      expect(requirement).not_to eql(other)
      expect(requirement).not_to eq(other)
    end

    it "returns false for an object that is not a requirement" do
      expect(requirement).not_to eq(requirement.name)
    end
  end

  describe "#hash" do
    subject(:requirement) { klass.new }

    it "is equal if names and tags are equal" do
      other = klass.new
      expect(requirement.hash).to eq(other.hash)
    end

    it "differs if names differ" do
      other = klass.new
      allow(other).to receive(:name).and_return("foo")
      expect(requirement.hash).not_to eq(other.hash)
    end

    it "differs if tags differ" do
      other = klass.new([:optional])
      expect(requirement.hash).not_to eq(other.hash)
    end
  end
end
