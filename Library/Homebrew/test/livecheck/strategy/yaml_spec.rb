# typed: true
# frozen_string_literal: true

require "livecheck/strategy"

RSpec.describe Homebrew::Livecheck::Strategy::Yaml do
  subject(:yaml) { described_class }

  def http_url = "https://brew.sh/blog/"
  let(:regex) { /^v?(\d+(?:\.\d+)+)$/i }
  let(:content) do
    <<~YAML
      versions:
        - version: 1.1.2
        - version: 1.1.2b
        - version: 1.1.2a
        - version: 1.1.1
        - version: 1.1.0
        - version: 1.1.0-rc3
        - version: 1.1.0-rc2
        - version: 1.1.0-rc1
        - version: 1.0.x-last
        - version: 1.0.3
        - version: 1.0.3-rc3
        - version: 1.0.3-rc2
        - version: 1.0.3-rc1
        - version: 1.0.2
        - version: 1.0.2-rc1
        - version: 1.0.1
        - version: 1.0.1-rc1
        - version: 1.0.0
        - version: 1.0.0-rc1
        - other: version is omitted from this object for testing
    YAML
  end
  let(:content_simple) { "version: 1.2.3" }
  # This should produce a `Psych::SyntaxError` (`did not find expected comment
  # or line break while scanning a block scalar`)
  let(:matches) do
    {
      content: ["1.1.2", "1.1.1", "1.1.0", "1.0.3", "1.0.2", "1.0.1", "1.0.0"],
      simple:  ["1.2.3"],
    }
  end

  describe "::match?" do
    it "returns true for an HTTP URL" do
      expect(yaml.match?(http_url)).to be true
    end

    it "returns false for a non-HTTP URL" do
      expect(yaml.match?("ftp://brew.sh/")).to be false
    end
  end

  describe "::parse_yaml" do
    it "returns an object when given valid content" do
      expect(yaml.parse_yaml(content_simple)).to be_an_instance_of(Hash)
    end
  end

  describe "::versions_from_content" do
    it "returns an empty array when given a block but content is blank" do
      expect(yaml.versions_from_content("", regex) { "1.2.3" }).to eq([])
    end

    it "errors if provided content is not valid YAML" do
      expect { yaml.versions_from_content(">~") { [] } }
        .to raise_error(RuntimeError, "Content could not be parsed as YAML.")
    end

    it "extracts a version without a regex" do
      # Returning a string from block
      expect(yaml.versions_from_content(content_simple) { |yaml| yaml["version"] }).to eq(matches[:simple])
    end

    it "extracts a version with a regex" do
      expect(yaml.versions_from_content(content_simple, regex) { |yaml| yaml["version"][regex, 1] })
        .to eq(matches[:simple])
    end

    it "extracts an array of versions with a regex" do
      # Returning an array of strings from block
      expect(yaml.versions_from_content(content, regex) do |yaml, regex|
        yaml["versions"].select { |item| item["version"]&.match?(regex) }.map { |item| item["version"][regex, 1] }
      end).to eq(matches[:content])
    end

    it "allows a nil return from a block" do
      expect(yaml.versions_from_content(content_simple, regex) { next }).to eq([])
    end

    it "errors if a block uses two arguments but a regex is not given" do
      expect { yaml.versions_from_content(content_simple) { |yaml, regex| yaml["version"][regex, 1] } }
        .to raise_error("Two arguments found in `strategy` block but no regex provided.")
    end

    it "errors on an invalid return type from a block" do
      expect { yaml.versions_from_content(content_simple, regex) { 123 } }
        .to raise_error(TypeError, Homebrew::Livecheck::Strategy::INVALID_BLOCK_RETURN_VALUE_MSG)
    end
  end

  describe "::find_versions" do
    let(:match_data) do
      base = {
        matches: matches[:content].to_h { |v| [v, Version.new(v)] },
        regex:,
        url:     http_url,
      }

      {
        fetched:        base.merge({ content: }),
        cached:         base.merge({ cached: true }),
        cached_default: base.merge({ matches: {}, cached: true }),
      }
    end

    it "finds versions in fetched content" do
      allow(Homebrew::Livecheck::Strategy).to receive(:page_content).and_return({ content: })

      expect(yaml.find_versions(url: http_url, regex:) do |yaml, regex|
        yaml["versions"].select { |item| item["version"]&.match?(regex) }
                        .map { |item| item["version"][regex, 1] }
      end).to eq(match_data[:fetched])
    end

    it "finds versions in content using a block" do
      expect(yaml.find_versions(url: http_url, regex:, content:) do |yaml, regex|
        yaml["versions"].select { |item| item["version"]&.match?(regex) }
                        .map { |item| item["version"][regex, 1] }
      end).to eq(match_data[:cached])
    end

    it "finds versions in content using a block without a regex" do
      # NOTE: A regex should be provided using the `#regex` method in a
      #       `livecheck` block but we're using a regex literal in the
      #       `strategy` block here simply to ensure this method works as
      #       expected when a regex isn't provided.
      expect(yaml.find_versions(url: http_url, content:) do |yaml|
        regex = /^v?(\d+(?:\.\d+)+)$/i
        yaml["versions"].select { |item| item["version"]&.match?(regex) }
                        .map { |item| item["version"][regex, 1] }
      end).to eq(match_data[:cached].merge({ regex: nil }))
    end

    it "errors if a block is not provided" do
      expect { yaml.find_versions(url: http_url, content:) }
        .to raise_error(ArgumentError, "Yaml requires a `strategy` block")
    end

    it "returns default match_data when url is blank" do
      expect(yaml.find_versions(url: "", regex:, content:) { "1.2.3" })
        .to eq(match_data[:cached_default].merge({ url: "" }))
    end

    it "returns default match_data when content is blank" do
      expect(yaml.find_versions(url: http_url, regex:, content: "") { "1.2.3" })
        .to eq(match_data[:cached_default])
    end
  end
end
