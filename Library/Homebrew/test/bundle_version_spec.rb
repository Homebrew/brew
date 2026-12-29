# typed: strict
# frozen_string_literal: true

require "bundle_version"
require "plist"

RSpec.describe Homebrew::BundleVersion do
  describe "#<=>" do
    test_each([
      ["1.2.3", "3000", :<, "1.2.3", "4000"],
      ["1.2.3", "4000", :<=, "1.2.3", "4000"],
      ["1.2.3", "4000", :>=, "1.2.3", "4000"],
      ["1.2.4", "4000", :>, "1.2.3", "4000"],
      ["1.2.4", "3000", :<, "1.2.3", "4000"],
      ["1.06", nil, :<, "1.12", "1.12"],
      ["1.06", "471", :>, nil, "311"],
      ["1.2.3", nil, :<, "1.2.4", nil],
      [nil, "1.2.3", :<, nil, "1.2.4"],
      ["1.2.3", nil, :<, nil, "1.2.3"],
      [nil, "1.2.3", :>, "1.2.3", nil],
    ]) do |short, version, operator, other_short, other_version|
      it "compares #{[short, version]} #{operator} #{[other_short, other_version]}" do
        other = described_class.new(other_short, other_version)
        expect(described_class.new(short, version).public_send(operator, other)).to be(true)
      end
    end
  end

  describe "#nice_version" do
    expected_mappings = {
      ["1.2", nil]            => "1.2",
      [nil, "1.2.3"]          => "1.2.3",
      ["1.2", "1.2.3"]        => "1.2.3",
      ["1.2.3", "1.2"]        => "1.2.3",
      ["1.2.3", "8312"]       => "1.2.3,8312",
      ["2021", "2006"]        => "2021,2006",
      ["1.0", "1"]            => "1.0",
      ["1.0", "0"]            => "1.0",
      ["1.2.3.4000", "4000"]  => "1.2.3.4000",
      ["5", "5.0.45"]         => "5.0.45",
      ["2.5.2(3329)", "3329"] => "2.5.2,3329",
    }

    test_each_hash(expected_mappings) do |(short_version, version), expected_version|
      it "maps (#{short_version.inspect}, #{version.inspect}) to #{expected_version.inspect}" do
        expect(described_class.new(short_version, version).nice_version)
          .to eq expected_version
      end
    end
  end

  describe "#to_h" do
    test_each([
      ["1.2.3", "3000", { short_version: "1.2.3", version: "3000" }],
      [nil, "3000", { version: "3000" }],
      ["1.2.3", nil, { short_version: "1.2.3" }],
    ]) do |short_version, version, expected|
      it "includes only non-nil values for #{[short_version, version]}" do
        expect(described_class.new(short_version, version).to_h).to eq(expected)
      end
    end
  end

  describe "::from_info_plist_content" do
    it "converts numeric versions to strings" do
      plist = Plist.parse_xml(<<~XML, marshal: false)
        <plist version="1.0">
        <dict>
          <key>CFBundleShortVersionString</key>
          <real>1.2</real>
          <key>CFBundleVersion</key>
          <integer>3000</integer>
        </dict>
        </plist>
      XML

      expect(described_class.from_info_plist_content(plist)&.to_h).to eq({ short_version: "1.2", version: "3000" })
    end

    it "ignores versions that are empty collections" do
      plist = { "CFBundleShortVersionString" => [], "CFBundleVersion" => {} }

      expect(described_class.from_info_plist_content(plist)).to be_nil
    end
  end
end
