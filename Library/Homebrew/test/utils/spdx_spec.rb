# typed: true
# frozen_string_literal: true

require "utils/spdx"

RSpec.describe SPDX do
  describe ".license_data" do
    it "has the license list version" do
      expect(described_class.license_data["licenseListVersion"]).not_to be_nil
    end

    it "has the release date" do
      expect(described_class.license_data["releaseDate"]).not_to be_nil
    end

    it "has licenses" do
      expect(described_class.license_data["licenses"].length).not_to eq(0)
    end
  end

  describe ".exception_data" do
    it "has the license list version" do
      expect(described_class.exception_data["licenseListVersion"]).not_to be_nil
    end

    it "has the release date" do
      expect(described_class.exception_data["releaseDate"]).not_to be_nil
    end

    it "has exceptions" do
      expect(described_class.exception_data["exceptions"].length).not_to eq(0)
    end
  end

  describe ".latest_tag" do
    # It is memoised for the life of a process.
    def forget_latest_tag
      memo = :@latest_tag
      described_class.remove_instance_variable(memo) if described_class.instance_variable_defined?(memo)
    end

    before { forget_latest_tag }
    after { forget_latest_tag }

    it "is the tag of the latest release" do
      allow(GitHub::API).to receive(:open_rest)
        .with("https://api.github.com/repos/spdx/license-list-data/releases/latest")
        .and_return({ "tag_name" => "v3.27.0" })

      expect(described_class.latest_tag).to eq("v3.27.0")
    end
  end

  describe ".download_latest_license_data!" do
    let(:download_dir) { mktmpdir }

    it "downloads latest license data", :needs_network do
      described_class.download_latest_license_data! to: download_dir
      expect([download_dir/"spdx_licenses.json", download_dir/"spdx_exceptions.json"]).to all(exist)
    end

    it "downloads the licence and exception lists of the latest release", :aggregate_failures do
      allow(described_class).to receive(:latest_tag).and_return("v3.27.0")
      data_url = "https://raw.githubusercontent.com/spdx/license-list-data/refs/tags/v3.27.0/json/"

      expect(Utils::Curl).to receive(:curl_download)
        .with("#{data_url}licenses.json", to: download_dir/"spdx_licenses.json")
      expect(Utils::Curl).to receive(:curl_download)
        .with("#{data_url}exceptions.json", to: download_dir/"spdx_exceptions.json")

      described_class.download_latest_license_data! to: download_dir
    end
  end

  describe ".parse_license_expression" do
    test_each([
      ["MIT", ["MIT"]],
      ["Apache-2.0+", ["Apache-2.0+"]],
      [{ any_of: ["MIT", "0BSD"] }, ["MIT", "0BSD"]],
      [{ all_of: ["MIT", "0BSD"] }, ["MIT", "0BSD"]],
      [{ any_of: ["MIT", "EPL-1.0+"] }, ["MIT", "EPL-1.0+"]],
      [["MIT", "EPL-1.0+"], ["MIT", "EPL-1.0+"]],
      [:public_domain, [:public_domain]],
      [:cannot_represent, [:cannot_represent]],
    ]) do |expression, licenses|
      it "extracts the licenses from #{expression.inspect}" do
        expect(described_class.parse_license_expression(expression).first).to eq(licenses)
      end
    end

    it "returns license and exception" do
      license_expression = { "MIT" => { with: "LLVM-exception" } }
      expect(described_class.parse_license_expression(license_expression)).to eq [["MIT"], ["LLVM-exception"]]
    end

    it "returns licenses and exceptions for complex license expressions" do
      license_expression = { any_of: [
        "MIT",
        :public_domain,
        # The final array item is legitimately a hash in the case of license expressions.
        {
          all_of: ["0BSD", "Zlib"],
          "curl" => { with: "LLVM-exception" },
        },
      ] }
      result = [["MIT", :public_domain, "curl", "0BSD", "Zlib"], ["LLVM-exception"]]
      expect(described_class.parse_license_expression(license_expression)).to eq result
    end
  end

  describe ".valid_license?" do
    it "returns true for valid license identifier" do
      expect(described_class.valid_license?("MIT")).to be true
    end

    it "returns false for invalid license identifier" do
      expect(described_class.valid_license?("foo")).to be false
    end

    it "returns true for deprecated license identifier" do
      expect(described_class.valid_license?("GPL-1.0")).to be true
    end

    it "returns true for license identifier with plus" do
      expect(described_class.valid_license?("Apache-2.0+")).to be true
    end

    it "returns true for :public_domain" do
      expect(described_class.valid_license?(:public_domain)).to be true
    end

    it "returns true for :cannot_represent" do
      expect(described_class.valid_license?(:cannot_represent)).to be true
    end

    it "returns false for invalid symbol" do
      expect(described_class.valid_license?(:invalid_symbol)).to be false
    end
  end

  describe ".deprecated_license?" do
    it "returns true for deprecated license identifier" do
      expect(described_class.deprecated_license?("GPL-1.0")).to be true
    end

    it "returns true for deprecated license identifier with plus" do
      expect(described_class.deprecated_license?("GPL-1.0+")).to be true
    end

    it "returns false for non-deprecated license identifier" do
      expect(described_class.deprecated_license?("MIT")).to be false
    end

    it "returns false for non-deprecated license identifier with plus" do
      expect(described_class.deprecated_license?("EPL-1.0+")).to be false
    end

    it "returns false for invalid license identifier" do
      expect(described_class.deprecated_license?("foo")).to be false
    end

    it "returns false for :public_domain" do
      expect(described_class.deprecated_license?(:public_domain)).to be false
    end

    it "returns false for :cannot_represent" do
      expect(described_class.deprecated_license?(:cannot_represent)).to be false
    end
  end

  describe ".valid_license_exception?" do
    it "returns true for valid license exception identifier" do
      expect(described_class.valid_license_exception?("LLVM-exception")).to be true
    end

    it "returns false for invalid license exception identifier" do
      expect(described_class.valid_license_exception?("foo")).to be false
    end

    it "returns false for deprecated license exception identifier" do
      expect(described_class.valid_license_exception?("Nokia-Qt-exception-1.1")).to be false
    end
  end

  describe ".license_expression_to_string" do
    it "returns a single license" do
      expect(described_class.license_expression_to_string("MIT")).to eq "MIT"
    end

    it "returns a single license with plus" do
      expect(described_class.license_expression_to_string("Apache-2.0+")).to eq "Apache-2.0+"
    end

    it "returns multiple licenses with :any" do
      expect(described_class.license_expression_to_string({ any_of: ["MIT", "0BSD"] })).to eq "MIT OR 0BSD"
    end

    it "returns multiple licenses with :all" do
      expect(described_class.license_expression_to_string({ all_of: ["MIT", "0BSD"] })).to eq "MIT AND 0BSD"
    end

    it "returns multiple licenses with plus" do
      expect(described_class.license_expression_to_string({ any_of: ["MIT", "EPL-1.0+"] })).to eq "MIT OR EPL-1.0+"
    end

    it "returns license and exception" do
      license_expression = { "MIT" => { with: "LLVM-exception" } }
      expect(described_class.license_expression_to_string(license_expression)).to eq "MIT WITH LLVM-exception"
    end

    it "returns licenses and exceptions for complex license expressions" do
      license_expression = { any_of: [
        "MIT",
        :public_domain,
        # The final array item is legitimately a hash in the case of license expressions.
        {
          all_of: ["0BSD", "Zlib"],
          "curl" => { with: "LLVM-exception" },
        },
      ] }
      result = "MIT OR LicenseRef-Homebrew-public-domain OR (0BSD AND Zlib) OR (curl WITH LLVM-exception)"
      expect(described_class.license_expression_to_string(license_expression)).to eq result
    end

    it "returns :public_domain" do
      expect(described_class.license_expression_to_string(:public_domain)).to eq "LicenseRef-Homebrew-public-domain"
    end

    it "returns :cannot_represent" do
      result = "LicenseRef-Homebrew-cannot-represent"
      expect(described_class.license_expression_to_string(:cannot_represent)).to eq result
    end
  end

  describe ".truncate_license" do
    it "returns the license unchanged when within the limit" do
      expect(described_class.truncate_license("MIT AND Apache-2.0")).to eq "MIT AND Apache-2.0"
    end

    it "truncates an over-long conjunction to a valid prefix with a marker" do
      license = "MIT AND Apache-2.0 AND BSD-3-Clause AND GPL-2.0-only"
      expect(described_class.truncate_license(license, limit: 40)).to eq "MIT AND LicenseRef-Homebrew-truncated"
    end

    it "falls back to :cannot_represent for over-long disjunctions" do
      license = "MIT OR Apache-2.0 OR BSD-3-Clause OR GPL-2.0-only"
      expect(described_class.truncate_license(license, limit: 40)).to eq "LicenseRef-Homebrew-cannot-represent"
    end

    it "falls back to :cannot_represent when even the first term does not fit" do
      license = "Apache-2.0 AND MIT AND BSD-3-Clause AND ISC"
      expect(described_class.truncate_license(license, limit: 20)).to eq "LicenseRef-Homebrew-cannot-represent"
    end

    it "keeps a bracketed conjunction whole when truncating" do
      license = "(MIT AND 0BSD) AND Apache-2.0 AND BSD-3-Clause AND ISC"
      expect(described_class.truncate_license(license, limit: 50))
        .to eq "(MIT AND 0BSD) AND LicenseRef-Homebrew-truncated"
    end
  end

  describe ".string_to_license_expression" do
    it "returns the correct result for 'and', 'or' and 'with'" do
      expr_string = "Apache-2.0 and (Apache-2.0 with LLVM-exception) and (MIT or NCSA)"
      expect(described_class.string_to_license_expression(expr_string)).to eq({
        all_of: [
          "Apache-2.0",
          { "Apache-2.0" => { with: "LLVM-exception" } },
          { any_of: ["MIT", "NCSA"] },
        ],
      })
    end

    it "returns the correct result for 'AND', 'OR' and 'WITH'" do
      expr_string = "Apache-2.0 AND (Apache-2.0 WITH LLVM-exception) AND (MIT OR NCSA)"
      expect(described_class.string_to_license_expression(expr_string)).to eq({
        all_of: [
          "Apache-2.0",
          { "Apache-2.0" => { with: "LLVM-exception" } },
          { any_of: ["MIT", "NCSA"] },
        ],
      })
    end

    # The final array item is legitimately a hash in the case of license expressions.
    it "handles nested brackets" do
      expect(described_class.string_to_license_expression("A AND (B OR (C AND D))")).to eq({
        all_of: [
          "A",
          { any_of: [
            "B",
            { all_of: ["C", "D"] },
          ] },
        ],
      })
    end

    it "keeps operators before a nested bracket in their own group" do
      expect(described_class.string_to_license_expression("A OR (B AND (C OR D))")).to eq({
        any_of: [
          "A",
          { all_of: [
            "B",
            { any_of: ["C", "D"] },
          ] },
        ],
      })
    end

    it "returns :public_domain" do
      expect(described_class.string_to_license_expression("LicenseRef-Homebrew-public-domain")).to eq :public_domain
    end

    it "returns :cannot_represent" do
      expr_string = "LicenseRef-Homebrew-cannot-represent"
      expect(described_class.string_to_license_expression(expr_string)).to eq :cannot_represent
    end
  end

  describe ".license_version_info" do
    it "returns license without version" do
      expect(described_class.license_version_info("MIT")).to eq ["MIT"]
    end

    it "returns :public_domain without version" do
      expect(described_class.license_version_info(:public_domain)).to eq [:public_domain]
    end

    it "returns license with version" do
      expect(described_class.license_version_info("Apache-2.0")).to eq ["Apache", "2.0", false]
    end

    it "returns license with version and plus" do
      expect(described_class.license_version_info("Apache-2.0+")).to eq ["Apache", "2.0", true]
    end

    it "returns more complicated license with version" do
      expect(described_class.license_version_info("CC-BY-3.0-AT")).to eq ["CC-BY", "3.0", false]
    end

    it "returns more complicated license with version and plus" do
      expect(described_class.license_version_info("CC-BY-3.0-AT+")).to eq ["CC-BY", "3.0", true]
    end

    it "returns license with -only" do
      expect(described_class.license_version_info("GPL-3.0-only")).to eq ["GPL", "3.0", false]
    end

    it "returns license with -or-later" do
      expect(described_class.license_version_info("GPL-3.0-or-later")).to eq ["GPL", "3.0", true]
    end
  end

  describe ".licenses_forbid_installation?" do
    def mit_forbidden = { "MIT" => described_class.license_version_info("MIT") }
    let(:epl_1_forbidden) { { "EPL-1.0" => described_class.license_version_info("EPL-1.0") } }
    let(:multiple_forbidden) do
      {
        "MIT"  => described_class.license_version_info("MIT"),
        "0BSD" => described_class.license_version_info("0BSD"),
      }
    end
    let(:any_of_license) { { any_of: ["MIT", "0BSD"] } }
    let(:nested_licenses) do
      {
        any_of: [
          "MIT",
          { "MIT" => { with: "LLVM-exception" } },
          { any_of: ["MIT", "0BSD"] },
        ],
      }
    end
    let(:license_exception) { { "MIT" => { with: "LLVM-exception" } } }

    it "allows installation without a license" do
      expect(described_class.licenses_forbid_installation?(nil, mit_forbidden)).to be false
    end

    it "allows installation with no forbidden licenses" do
      expect(described_class.licenses_forbid_installation?("MIT", {})).to be false
    end

    it "allows installation with non-forbidden license" do
      expect(described_class.licenses_forbid_installation?("0BSD", mit_forbidden)).to be false
    end

    it "forbids installation with forbidden license" do
      expect(described_class.licenses_forbid_installation?("MIT", mit_forbidden)).to be true
    end

    it "allows installation of later license version" do
      expect(described_class.licenses_forbid_installation?("EPL-2.0", epl_1_forbidden)).to be false
    end

    it "forbids installation of later license version with plus in forbidden license list" do
      forbidden = { "EPL-1.0+" => described_class.license_version_info("EPL-1.0+") }
      expect(described_class.licenses_forbid_installation?("EPL-2.0", forbidden)).to be true
    end

    it "allows installation when one of the any_of licenses is allowed" do
      expect(described_class.licenses_forbid_installation?(any_of_license, mit_forbidden)).to be false
    end

    it "forbids installation when none of the any_of licenses are allowed" do
      expect(described_class.licenses_forbid_installation?(any_of_license, multiple_forbidden)).to be true
    end

    it "forbids installation when one of the all_of licenses is allowed" do
      expect(described_class.licenses_forbid_installation?({ all_of: ["MIT", "0BSD"] }, mit_forbidden)).to be true
    end

    it "allows installation with license + exception that aren't forbidden" do
      expect(described_class.licenses_forbid_installation?(license_exception, epl_1_forbidden)).to be false
    end

    it "forbids installation with license + exception that are't forbidden" do
      expect(described_class.licenses_forbid_installation?(license_exception, mit_forbidden)).to be true
    end

    it "allows installation with nested licenses with no forbidden licenses" do
      expect(described_class.licenses_forbid_installation?(nested_licenses, epl_1_forbidden)).to be false
    end

    it "allows installation with nested licenses when second hash item matches" do
      expect(described_class.licenses_forbid_installation?(nested_licenses, mit_forbidden)).to be false
    end

    it "forbids installation with nested licenses when all licenses are forbidden" do
      expect(described_class.licenses_forbid_installation?(nested_licenses, multiple_forbidden)).to be true
    end
  end

  describe ".forbidden_licenses_include?" do
    let(:mit_forbidden) { { "MIT" => described_class.license_version_info("MIT") } }
    let(:epl_1_forbidden) { { "EPL-1.0" => described_class.license_version_info("EPL-1.0") } }
    let(:epl_1_plus_forbidden) { { "EPL-1.0+" => described_class.license_version_info("EPL-1.0+") } }

    it "returns false with no forbidden licenses" do
      expect(described_class.forbidden_licenses_include?("MIT", {})).to be false
    end

    it "returns false with no matching forbidden licenses" do
      expect(described_class.forbidden_licenses_include?("MIT", epl_1_forbidden)).to be false
    end

    it "returns true with matching license" do
      expect(described_class.forbidden_licenses_include?("MIT", mit_forbidden)).to be true
    end

    it "returns false with later version of forbidden license" do
      expect(described_class.forbidden_licenses_include?("EPL-2.0", epl_1_forbidden)).to be false
    end

    it "returns true with later version of forbidden license with later versions forbidden" do
      expect(described_class.forbidden_licenses_include?("EPL-2.0", epl_1_plus_forbidden)).to be true
    end
  end
end
