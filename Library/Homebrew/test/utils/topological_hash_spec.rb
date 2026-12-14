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
    it "loads shared cask dependencies once per graph" do
      parents = %w[first second].map do |token|
        Cask::Cask.new(token) { depends_on cask: "shared" }
      end
      expect(Cask::CaskLoader).to receive(:load).with("shared", config: nil)
                                                .twice
                                                .and_return(Cask::Cask.new("shared"))

      2.times { described_class.graph_package_dependencies(parents) }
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

    it "returns a topological hash", :aggregate_failures do
      formula1 = graph_formula("homebrew-test-formula1")
      formula2 = graph_formula("homebrew-test-formula2", dependency: formula1.name)
      formula3 = graph_formula("homebrew-test-formula3", dependency: "homebrew-test-formula4")
      formula4 = graph_formula("homebrew-test-formula4", dependency: formula3.name)

      cask1 = graph_cask("homebrew-test-cask1")
      cask2 = graph_cask("homebrew-test-cask2", cask: cask1.token, formula: formula1.name)
      cask3 = graph_cask("homebrew-test-cask3", cask: cask2.token)

      formulae = [formula1, formula2, formula3, formula4]
      formulae.each { |f| stub_formula_loader f }
      [cask1, cask2, cask3].each { |cask| stub_cask_loader cask }

      expect(described_class.graph_package_dependencies([*formulae, cask1, cask2, cask3])).to eq({
        formula1 => [],
        formula2 => [formula1],
        formula3 => [formula4],
        formula4 => [formula3],
        cask1    => [],
        cask2    => [formula1, cask1],
        cask3    => [cask2],
      })

      sorted = [formula1, cask1, cask2, cask3, formula2]
      expect(described_class.graph_package_dependencies([cask3, cask2, cask1, formula2,
                                                         formula1]).tsort).to eq sorted
      expect(described_class.graph_package_dependencies([cask3, formula2]).tsort).to eq sorted

      expect { described_class.graph_package_dependencies([formula3, formula4]).tsort }.to raise_error TSort::Cyclic
    end
  end
end
