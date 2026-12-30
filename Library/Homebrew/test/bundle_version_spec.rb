# typed: strict
# frozen_string_literal: true

require "bundle_version"
require "plist"

RSpec.describe Homebrew::BundleVersion do
  describe "::new" do
    it "raises an error when both versions are empty" do
      expect { described_class.new(nil, "") }
        .to raise_error(ArgumentError, "`short_version` and `version` cannot both be `nil` or empty")
    end
  end

  describe "::from_info_plist" do
    it "reads the versions from the property list that `plutil` converts to XML" do
      info_plist = Pathname("Test.app/Contents/Info.plist")
      xml = { "CFBundleShortVersionString" => "1.2.3", "CFBundleVersion" => "456" }.to_plist
      status = instance_double(Process::Status, success?: true, exitstatus: 0)
      allow(SystemCommand).to receive(:run)
        .with("plutil", hash_including(args: ["-convert", "xml1", "-o", "-", info_plist]))
        .and_return(SystemCommand::Result.new([], [[:stdout, xml]], status, secrets: []))

      expect(described_class.from_info_plist(info_plist)&.to_h).to eq({ short_version: "1.2.3", version: "456" })
    end
  end

  describe "::from_package_info" do
    sig { params(content: String).returns(Pathname) }
    def package_info(content)
      path = mktmpdir/"PackageInfo"
      path.write "<pkg-info>#{content}</pkg-info>"
      path
    end

    it "returns the versions of the bundle named by `bundle-version`" do
      path = package_info(<<~XML)
        <bundle id="sh.brew.helper" CFBundleShortVersionString="0.1" CFBundleVersion="1"/>
        <bundle id="sh.brew.test" CFBundleShortVersionString="1.2.3" CFBundleVersion="456"/>
        <bundle-version><bundle id="sh.brew.test"/></bundle-version>
      XML

      expect(described_class.from_package_info(path)&.to_h).to eq({ short_version: "1.2.3", version: "456" })
    end

    it "returns nil when no bundle version can be determined", :aggregate_failures do
      unnamed_bundle = package_info('<bundle id="sh.brew.test" CFBundleVersion="456"/>')
      unversioned_bundle = package_info('<bundle-version><bundle id="sh.brew.test"/></bundle-version>')

      expect(described_class.from_package_info(unnamed_bundle)).to be_nil
      expect(described_class.from_package_info(unversioned_bundle)).to be_nil
    end
  end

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
