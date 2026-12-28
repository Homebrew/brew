# typed: true
# frozen_string_literal: true

require "dev-cmd/test-bot"
require "test_bot"

RSpec.describe Homebrew::TestBot::FormulaeDependents do
  subject(:formulae_dependents) do
    described_class.new(tap: nil, git: nil, dry_run: false, fail_fast: false, verbose: false)
  end

  describe "#run!" do
    subject(:formulae_dependents) do
      described_class.new(tap: nil, git: nil, dry_run: true, fail_fast: false, verbose: false)
    end

    before do
      ENV.delete("GITHUB_ACTIONS")
      allow(formulae_dependents).to receive(:previous_run_artifact_specifier).and_return("macos")
      allow(Utils).to receive(:popen_read).and_call_original
      # `run!` checks the exit status of `brew deps`.
      allow(Utils).to receive(:popen_read).with("brew", any_args) { Utils.popen_read("true") }
      allow(Utils).to receive(:safe_popen_read).and_call_original
      allow(Utils).to receive(:safe_popen_read).with("brew", any_args).and_return("")
    end

    def run_dependents(*args)
      mktmpdir.cd { formulae_dependents.run!(args: Homebrew::Cmd::TestBotCmd.new(["--dry-run", *args]).args) }
    end

    context "with a bottled dependent" do
      let(:dependent) do
        formula("foo") do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/foo-1.0.tar.gz"
          depends_on "bar"
          bottle { sha256 cellar: :any_skip_relocation, Utils::Bottles.tag.to_sym => TEST_SHA256 }
          test { true }
        end
      end

      before do
        stub_formula_loader dependent
        stub_formula_loader(formula("bar") do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/bar-1.0.tar.gz"
          bottle { sha256 cellar: :any_skip_relocation, Utils::Bottles.tag.to_sym => TEST_SHA256 }
        end)
        allow(Utils).to receive(:safe_popen_read).with("brew", "uses", any_args).and_return("foo\n")
        formulae_dependents.testing_formulae = ["bar"]
      end

      def fetch_commands = formulae_dependents.steps.map(&:command).select { |command| command[1] == "fetch" }

      it "skips the dependent install when a dependency download fails" do
        allow(formulae_dependents).to receive(:test).and_call_original
        allow(formulae_dependents).to receive(:test).with("brew", "fetch", "--retry", "bar") do
          formulae_dependents.test("false", dry_run: false)
        end
        run_dependents

        expect(formulae_dependents.steps.last&.command).to eq(["false"])
      end

      it "fetches test resources only for the bottled dependent being tested" do
        run_dependents

        expect(fetch_commands).to eq([%w[brew fetch --retry --test foo], %w[brew fetch --retry bar]])
      end

      it "fetches test resources alongside source downloads" do
        run_dependents("--build-dependents-from-source")

        expect(fetch_commands.first(2))
          .to eq([%w[brew fetch --build-from-source --retry --test foo], %w[brew fetch --retry bar]])
      end

      it "skips a dependent that is also deprecated as disabled" do
        allow(dependent).to receive_messages(deprecated?: true, disabled?: true)

        expect { run_dependents }.to output(/foo has been disabled\./).to_stderr
      end
    end

    context "with tested formulae" do
      before do
        allow(Utils::Bottles).to receive(:tag).and_return(Utils::Bottles::Tag.from_symbol(:arm64_linux))

        intel_only = formula "intel-only" do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/intel-only-1.0.tar.gz"
          depends_on arch: :x86_64
        end
        portable = formula "portable" do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/portable-1.0.tar.gz"
        end

        stub_formula_loader intel_only, call_original: true
        stub_formula_loader portable
      end

      it "installs bottles for formulae this runner can build" do
        expect(formulae_dependents).to receive(:install_formula_from_bottle!)
          .with("portable", testing_formulae_dependents: true, dry_run: true)

        formulae_dependents.tested_formulae = ["portable"]
        run_dependents
      end

      it "skips bottles for formulae this runner cannot build" do
        expect(formulae_dependents).not_to receive(:install_formula_from_bottle!)

        formulae_dependents.tested_formulae = ["intel-only"]
        run_dependents
      end

      it "warns about formulae that cannot be loaded" do
        formulae_dependents.tested_formulae = ["unavailable"]

        expect { run_dependents }.to output(/No available formula with the name "unavailable"/).to_stderr
      end

      it "installs bottles after formulae that cannot be loaded" do
        allow(formulae_dependents).to receive(:opoo)

        expect(formulae_dependents).to receive(:install_formula_from_bottle!)
          .with("portable", testing_formulae_dependents: true, dry_run: true)

        formulae_dependents.tested_formulae = ["unavailable", "portable"]
        run_dependents
      end
    end

    context "when choosing dependents to build from source" do
      let(:foo) do
        formula("foo") do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          depends_on "dependent"
        end
      end
      let(:dependent) do
        formula("dependent") do
          T.bind(self, T.class_of(Formula))
          url "dependent-1.0"
          depends_on "dependency"
          bottle { sha256 cellar: :any_skip_relocation, Utils::Bottles.tag.to_sym => TEST_SHA256 }
        end
      end
      let(:dependency) do
        formula("dependency") do
          T.bind(self, T.class_of(Formula))
          url "dependency-1.0"
          depends_on "unbottled"
          depends_on "build-only" => :build
          depends_on "test-only" => :test
          depends_on "optional" => :optional
          bottle { sha256 cellar: :any_skip_relocation, Utils::Bottles.tag.to_sym => TEST_SHA256 }
        end
      end
      let(:unbottled) { formula("unbottled", url: "unbottled-1.0") }

      before { [foo, dependent, dependency, unbottled].each { |f| stub_formula_loader f } }

      def source_dependents(tested: [])
        formulae_dependents.testing_formulae = tested
        run_dependents
        formulae_dependents.split_source_dependents([[foo, foo.deps.to_a]]).first.map(&:first)
      end

      it "rejects a bottled dependency with an unbottled recursive runtime dependency" do
        expect(source_dependents).to be_empty
      end

      it "rejects a built dependency with an unbottled recursive runtime dependency" do
        allow(dependent).to receive(:bottle_specification).and_return(BottleSpecification.new)

        expect(source_dependents(tested: ["dependent"])).to be_empty
      end

      it "accepts a recursive runtime dependency built in this run" do
        expect(source_dependents(tested: ["unbottled"])).to eq([foo])
      end

      it "accepts an older compatible bottle for a recursive runtime dependency" do
        allow(unbottled.bottle_specification).to receive(:tag?).and_return(false)
        allow(unbottled.bottle_specification).to receive(:tag?)
          .with(Utils::Bottles.tag, no_older_versions: false)
          .and_return(true)

        expect(source_dependents).to eq([foo])
      end
    end
  end

  describe "#dependents_for_shard" do
    context "with mutually dependent formulae" do
      let!(:dependency) { formula("dependent-a", url: "https://brew.sh/dependent-a-1.0.tar.gz") }

      let!(:dependent) do
        formula "dependent-b" do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/dependent-b-1.0.tar.gz"
          depends_on "dependent-a"
        end
      end

      let!(:independent) { formula("dependent-c", url: "https://brew.sh/dependent-c-1.0.tar.gz") }

      before do
        stub_formula_loader dependency
        stub_formula_loader dependent
        stub_formula_loader independent
      end

      it "keeps them in the same shard" do
        shard = formulae_dependents.dependents_for_shard(
          [
            [dependency, dependency.deps.to_a],
            [dependent, dependent.deps.to_a],
            [independent, independent.deps.to_a],
          ],
          "1/2",
        )

        expect(shard.map { |formula, _| formula.name }).to contain_exactly("dependent-a", "dependent-b")
      end
    end

    it "rejects invalid shard indexes" do
      expect { formulae_dependents.dependents_for_shard([], "2/1") }
        .to raise_error(UsageError, /must not be greater/)
    end

    it "returns no formulae for an empty shard" do
      dependent = formula "dependent-a" do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/dependent-a-1.0.tar.gz"
      end

      expect(formulae_dependents.dependents_for_shard([[dependent, dependent.deps.to_a]], "2/2")).to be_empty
    end
  end

  describe "#split_source_dependents" do
    let(:dependents) { dependents_hash.values }
    let(:dependents_hash) do
      14.downto(6).to_h do |i|
        f = formula "dependent-#{i}" do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/dependent-#{i}/1.0.tar.gz"
          depends_on "dependency"
        end
        [i, [f, f.deps.to_a]]
      end
    end
    let(:unbottled_dependency) do
      formula "unbottled-dependency" do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/unbottled-dependency/1.0.tar.gz"
        depends_on "dependency"
      end
    end

    before do
      stub_formula_loader(
        formula("dependency", url: "https://brew.sh/dependency/1.0.tar.gz"),
      )
      allow(Homebrew::API::Analytics).to receive(:fetch).with("install", 90).and_return({
        "items" => 1.upto(20).map { |i| { "number" => i, "formula" => "dependent-#{i}" } },
      })
      allow(formulae_dependents).to receive_messages(
        build_dependent_from_source?: true,
        bottled_or_built?:            true,
      )
    end

    context "with unbottled dependency" do
      let(:source_dependents) { dependents_hash.values }

      let(:dependent_with_unbottled_dep) do
        formula "dependent-5" do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/dependent-5/1.0.tar.gz"
          depends_on "dependency"
          depends_on "unbottled-dependency"
        end
      end

      before do
        stub_formula_loader unbottled_dependency
        allow(formulae_dependents).to receive(:bottled_or_built?).with(unbottled_dependency, []).and_return(false)

        source_dependents
      end

      it "does not source build dependents" do
        not_source_dependent = [dependent_with_unbottled_dep, dependent_with_unbottled_dep.deps.to_a]
        dependents_hash[5] = not_source_dependent

        expect(formulae_dependents.split_source_dependents(dependents)).to eq [
          source_dependents,
          [not_source_dependent],
        ]
      end
    end

    it "limits total source build dependents to upper bound and orders on analytics", :aggregate_failures do
      expect(formulae_dependents.split_source_dependents(dependents, 1)).to eq [
        [dependents_hash.fetch(6)],
        7.upto(14).map { dependents_hash.fetch(it) },
      ]
      expect(formulae_dependents.split_source_dependents(dependents, 5)).to eq [
        6.upto(10).map { dependents_hash.fetch(it) },
        11.upto(14).map { dependents_hash.fetch(it) },
      ]
      expect(formulae_dependents.split_source_dependents(dependents, 7)).to eq [
        6.upto(12).map { dependents_hash.fetch(it) },
        13.upto(14).map { dependents_hash.fetch(it) },
      ]
    end
  end
end
