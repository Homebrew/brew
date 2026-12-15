# typed: strict
# frozen_string_literal: true

require "formula_info"

RSpec.describe FormulaInfo, :integration_test do
  sig { returns(FormulaInfo) }
  let(:info) do
    setup_test_formula "testball"
    info = described_class.lookup("testball")
    raise "#{described_class}.lookup(testball) returned nil" if info.nil?

    info
  end

  it "tests the FormulaInfo class", :aggregate_failures do
    expect(info).to have_attributes({ revision: 0, bottle_tags: [], bottle_info: nil, bottle_info_any: nil,
                                      any_bottle_tag: nil })
    version = info.version(:stable)
    expect(version.to_s).to eq("0.1")
    expect(info.pkg_version).to eq(PkgVersion.new(version, 0))
  end
end
