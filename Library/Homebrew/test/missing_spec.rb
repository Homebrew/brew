# typed: strict
# frozen_string_literal: true

require "missing"

RSpec.describe Homebrew::Missing do
  describe ".deps" do
    it "only reports a cask dependency of an unknown type as missing when it is hidden", :aggregate_failures do
      cask = instance_double(Cask::Cask, full_name: "foo")
      tab = instance_double(Cask::Tab, runtime_dependencies: { "tap" => [{ "full_name" => "some/tap/bar" }] })
      allow(Cask::Tab).to receive(:for_cask).with(cask).and_return(tab)

      expect(described_class.deps([], [cask])).to eq({})
      expect(described_class.deps([], [cask], ["bar"])).to eq("foo" => ["some/tap/bar"])
    end
  end
end
