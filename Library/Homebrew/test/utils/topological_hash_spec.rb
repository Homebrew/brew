# typed: strict
# frozen_string_literal: true

require "utils/topological_hash"

RSpec.describe Utils::TopologicalHash do
  describe "#tsort" do
    it "returns a topologically sorted array" do
      a, b, c, d = Array.new(4) { instance_double(Formula) }
      hash = described_class.new
      hash[a] = [b, c]
      hash[b] = [c]
      hash[c] = []
      hash[d] = []
      expect(hash.tsort).to eq [c, b, a, d]
    end
  end

  describe "#strongly_connected_components" do
    it "returns an array of arrays" do
      a, b, c, d = Array.new(4) { instance_double(Formula) }
      hash = described_class.new
      hash[a] = [b]
      hash[b] = [c, d]
      hash[c] = [b]
      hash[d] = []
      expect(hash.strongly_connected_components).to eq [[d], [b, c], [a]]
    end
  end

  describe "::graph_package_dependencies" do
    context "with shared cask dependencies" do
      sig { returns(T::Array[Cask::Cask]) }
      let!(:parents) do
        %w[first second].map do |token|
          Cask::Cask.new(token) { depends_on cask: "shared" }
        end
      end

      it "loads each dependency once per graph" do
        expect(Cask::CaskLoader).to receive(:load).with("shared", config: nil)
                                                  .twice
                                                  .and_return(Cask::Cask.new("shared"))

        2.times { described_class.graph_package_dependencies(parents) }
      end
    end

    sig { params(name: String, dependency: T.nilable(String)).returns(Formula) }
    def graph_formula(name, dependency: nil)
      formula name do
        T.bind(self, T.class_of(Formula))
        url "foo"
        version "0.5"
        depends_on dependency if dependency
      end
    end

    sig { params(name: String, cask: T.nilable(String), formula: T.nilable(String)).returns(Cask::Cask) }
    def graph_cask(name, cask: nil, formula: nil)
      Cask::Cask.new(name) do
        url "foo"
        version "1.2.3"
        depends_on(cask:) if cask
        depends_on(formula:) if formula
      end
    end

    context "with dependencies across formulae and casks" do
      sig { returns([Cask::Cask, Cask::Cask, Cask::Cask]) }
      subject(:casks) do
        cask1 = graph_cask("homebrew-test-cask1")
        cask2 = graph_cask("homebrew-test-cask2", cask: cask1.token, formula: formulae.fetch(0).name)
        cask3 = graph_cask("homebrew-test-cask3", cask: cask2.token)
        [cask1, cask2, cask3]
      end

      sig { returns([Formula, Formula, Formula, Formula]) }
      let(:formulae) do
        formula1 = graph_formula("homebrew-test-formula1")
        formula2 = graph_formula("homebrew-test-formula2", dependency: formula1.name)
        formula3 = graph_formula("homebrew-test-formula3", dependency: "homebrew-test-formula4")
        formula4 = graph_formula("homebrew-test-formula4", dependency: formula3.name)
        [formula1, formula2, formula3, formula4]
      end

      before do
        formulae.each { |f| stub_formula_loader f }
        casks.each { |cask| stub_cask_loader cask }
      end

      it "returns a topological hash" do
        formula1, formula2, formula3, formula4 = formulae
        cask1, cask2, cask3 = casks
        expect(described_class.graph_package_dependencies(formulae + casks)).to eq({
          formula1 => [],
          formula2 => [formula1],
          formula3 => [formula4],
          formula4 => [formula3],
          cask1    => [],
          cask2    => [formula1, cask1],
          cask3    => [cask2],
        })
      end

      it "sorts a complete graph" do
        formula1, formula2 = formulae
        cask1, cask2, cask3 = casks
        sorted = [formula1, cask1, cask2, cask3, formula2]
        expect(described_class.graph_package_dependencies([cask3, cask2, cask1, formula2,
                                                           formula1]).tsort).to eq sorted
      end

      it "includes transitive dependencies in the sort" do
        formula1, formula2 = formulae
        cask1, cask2, cask3 = casks
        sorted = [formula1, cask1, cask2, cask3, formula2]
        expect(described_class.graph_package_dependencies([cask3, formula2]).tsort).to eq sorted
      end

      it "rejects cyclic dependencies" do
        expect { described_class.graph_package_dependencies(formulae.last(2)).tsort }.to raise_error TSort::Cyclic
      end
    end
  end
end
