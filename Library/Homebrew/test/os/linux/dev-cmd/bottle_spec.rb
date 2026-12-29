# typed: strict
# frozen_string_literal: true

require "dev-cmd/bottle"

RSpec.describe Homebrew::DevCmd::Bottle do
  describe "#bottle_keg" do
    # Bottles a keg of the formula whose only file refers to `reference`, a path under the keg's rack.
    sig { params(name: String, reference: String).returns(T::Boolean) }
    def relocatable_with_reference_to_own_rack?(name, reference)
      formula = formula(name, url: "https://brew.sh/#{name}-1.0.tar.gz")
      formula.libexec.mkpath
      tab = Tab.create(formula)
      tab.built_as_bottle = true
      tab.write
      (formula.libexec/"tool").binwrite("\0#{formula.rack}/#{reference}\0")
      directory = mktmpdir
      described_class.new([name]).bottle_keg(
        formula, Keg.new(formula.prefix), CoreTap.instance, directory/"#{name}.tar.gz", directory/"#{name}.tar",
        padded: false, runtime_names: []
      ).relocatable
    end

    it "treats GCC's references to its own keg as relocatable, as GCC can be moved as a whole" do
      expect(relocatable_with_reference_to_own_rack?("gcc@13", "1.0/libexec")).to be(true)
    end

    it "treats binutils' references to its own keg as relocatable" do
      expect(relocatable_with_reference_to_own_rack?("binutils", "1.0/libexec")).to be(true)
    end

    it "does not treat another formula's references to its own keg as relocatable" do
      expect(relocatable_with_reference_to_own_rack?("testball", "1.0/libexec")).to be(false)
    end
  end
end
