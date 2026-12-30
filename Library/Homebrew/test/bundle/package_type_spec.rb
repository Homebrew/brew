# typed: strict
# frozen_string_literal: true

require "bundle"

RSpec.describe Homebrew::Bundle::PackageType do
  describe "::install_verb" do
    it "defaults to installing" do
      expect(described_class.install_verb("foo")).to eq("Installing")
    end
  end

  describe "::dump_output" do
    it "defaults to the dump without descriptions or service restarts" do
      allow(Homebrew::Bundle).to receive(:register_package_type)
      package_type = Class.new(described_class) do
        define_singleton_method(:dump) { 'foo "bar"' }
      end

      expect(package_type.dump_output(describe: true, no_restart: true)).to eq('foo "bar"')
    end
  end
end
