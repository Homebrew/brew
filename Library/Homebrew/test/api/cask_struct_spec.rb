# typed: strict
# frozen_string_literal: true

require "api"

RSpec.describe Homebrew::API::CaskStruct do
  describe "::from_hash" do
    it "constructs a valid struct from a hash with all field types" do
      hash = {
        "sha256"               => "abc123",
        "version"              => "1.0.0",
        "ruby_source_checksum" => { sha256: "def456" },
        "names"                => ["Test Cask"],
        "desc"                 => "A test cask",
        "homepage"             => "https://example.com",
        "auto_updates"         => true,
        "languages"            => ["en"],
        "url_args"             => ["https://example.com/file.dmg"],
        "url_kwargs"           => { user_agent: ":fake" },
        "conflicts_with_args"  => { cask: ["other-cask"] },
        "depends_on_args"      => { macos: ">= :big_sur" },
        "container_args"       => { type: :zip },
        "deprecate_args"       => { date: "2025-01-01", because: :discontinued },
        "raw_artifacts"        => [[:app, ["Test.app"], {}, nil]],
        "raw_caveats"          => "Requires restart.",
      }

      struct = described_class.from_hash(hash)

      expect(struct).to have_attributes(
        sha256:       "abc123",
        version:      "1.0.0",
        names:        eq(["Test Cask"]),
        desc:         "A test cask",
        homepage:     "https://example.com",
        auto_updates: be(true),
        languages:    eq(["en"]),
      )
    end

    it "ignores unknown/extra keys" do
      hash = {
        "sha256"               => "abc123",
        "version"              => "1.0.0",
        "ruby_source_checksum" => { sha256: "def456" },
        "totally_unknown_key"  => "should be ignored",
        "another_unknown"      => 42,
      }

      expect { described_class.from_hash(hash) }.not_to raise_error
    end
  end

  describe "predicate methods" do
    it "defaults all predicates to false for a minimal struct" do
      struct = described_class.new(
        sha256:               "abc123",
        version:              "1.0.0",
        ruby_source_checksum: { sha256: "def456" },
      )

      Homebrew::API::CaskStruct::PREDICATES.each do |predicate|
        expect(struct.public_send(:"#{predicate}?")).to be(false),
                                                        "expected #{predicate}? to default to false"
      end
    end

    it "returns true when the corresponding _present field is set" do
      present_fields = Homebrew::API::CaskStruct::PREDICATES.to_h do |predicate|
        [:"#{predicate}_present", true]
      end

      struct = described_class.new(
        sha256:               "abc123",
        version:              "1.0.0",
        ruby_source_checksum: { sha256: "def456" },
        **present_fields,
      )

      Homebrew::API::CaskStruct::PREDICATES.each do |predicate|
        expect(struct.public_send(:"#{predicate}?")).to be(true),
                                                        "expected #{predicate}? to be true"
      end
    end
  end

  describe "#artifacts" do
    it "replaces placeholders in artifact arguments" do
      struct = described_class.new(
        sha256:               "abc123",
        version:              "1.0.0",
        ruby_source_checksum: { sha256: "def456" },
        raw_artifacts:        [[:app, ["#{HOMEBREW_CASK_APPDIR_PLACEHOLDER}/Test.app"], {}, nil]],
      )

      result = struct.artifacts(appdir: "/Applications")

      expect(result).to eq([[:app, ["/Applications/Test.app"], {}, nil]])
    end
  end

  describe "#caveats" do
    it "replaces placeholders in caveats string" do
      struct = described_class.new(
        sha256:               "abc123",
        version:              "1.0.0",
        ruby_source_checksum: { sha256: "def456" },
        raw_caveats:          "Installed to #{HOMEBREW_PREFIX_PLACEHOLDER}/bin",
      )

      result = struct.caveats(appdir: "/Applications")

      expect(result).to eq("Installed to #{HOMEBREW_PREFIX}/bin")
    end

    it "returns nil when raw_caveats is nil" do
      struct = described_class.new(
        sha256:               "abc123",
        version:              "1.0.0",
        ruby_source_checksum: { sha256: "def456" },
      )

      expect(struct.caveats(appdir: "/Applications")).to be_nil
    end
  end

  describe "#localise" do
    it "selects matching locale groups and falls back to the default" do
      struct = described_class.new(
        sha256:              "english",
        version:             "1.0.0",
        url_args:            ["https://example.com/en.dmg"],
        language_variations: [
          {
            languages: ["zh", "CN"],
            value:     "zh-CN",
            overrides: {
              "sha256"   => "chinese",
              "url_args" => ["https://example.com/zh.dmg"],
              "names"    => [":Chinese"],
            },
          },
          { languages: ["en"], default: true, value: "en-US", overrides: {} },
        ],
      )

      chinese = struct.localise(["zh-Hans-CN"])
      default = struct.localise(["fr"])

      expect([
        [chinese.sha256, chinese.url_args, chinese.names, struct.language(["zh-Hans-CN"])],
        [default.sha256, default.url_args, struct.language(["fr"])],
      ]).to eq([
        ["chinese", ["https://example.com/zh.dmg"], [":Chinese"], "zh-CN"],
        ["english", ["https://example.com/en.dmg"], "en-US"],
      ])
    end

    it "skips languages that are not valid locales" do
      struct = described_class.new(
        sha256:              "english",
        version:             "1.0.0",
        language_variations: [
          { languages: ["zh"], value: "zh-CN", overrides: {} },
          { languages: ["en"], default: true, value: "en-US", overrides: {} },
        ],
      )

      expect(struct.language(["not a locale", "zh"])).to eq("zh-CN")
    end
  end

  describe "#==" do
    it "is not equal to something that is not a cask struct" do
      struct = described_class.new(sha256: "abc123", version: "1.0.0")

      expect(struct).not_to eq(struct.serialize)
    end
  end

  specify "#serialize_artifact_args", :aggregate_failures do
    struct = described_class.new(
      sha256:               "abc123",
      version:              "1.0.0",
      ruby_source_checksum: { sha256: "def456" },
    )

    expect(struct.serialize_artifact_args([:preflight, [], {}, -> {}]))
      .to eq([:preflight, [], {}, :empty_block])

    expect(struct.serialize_artifact_args([:preflight, ["foo"], { bar: "baz" }, nil]))
      .to eq([:preflight, ["foo"], { bar: "baz" }, nil])
  end

  it "preserves zero values in serialized artifact arguments" do
    struct = described_class.new(
      sha256:               "abc123",
      version:              "1.0.0",
      ruby_source_checksum: { sha256: "def456" },
      raw_artifacts:        [
        [
          :pkg,
          ["Test.pkg"],
          { choices: [{ choiceIdentifier: "choice1", choiceAttribute: "selected", attributeSetting: 0 }] },
          nil,
        ],
      ],
    )

    expect(struct.serialize.fetch("raw_artifacts"))
      .to eq([
        [
          ":pkg",
          ["Test.pkg"],
          { ":choices" => [{ ":choiceIdentifier" => "choice1", ":choiceAttribute" => "selected",
                             ":attributeSetting" => 0 }] },
        ],
      ])
  end

  it "preserves false values in serialized artifact arguments" do
    struct = described_class.new(
      sha256:               "abc123",
      version:              "1.0.0",
      ruby_source_checksum: { sha256: "def456" },
      raw_artifacts:        [
        [
          :uninstall,
          [],
          { script: { executable: "/usr/bin/pkill", must_succeed: false } },
          nil,
        ],
      ],
    )

    expect(struct.serialize.fetch("raw_artifacts"))
      .to eq([
        [
          ":uninstall",
          { ":script" => { ":executable" => "/usr/bin/pkill", ":must_succeed" => false } },
        ],
      ])
  end

  describe "::deserialize_artifact_args" do
    it "supplies defaults for omitted arguments" do
      expect(described_class.deserialize_artifact_args([:foo])).to eq([:foo, [], {}, nil])
    end

    it "preserves positional arguments" do
      expect(described_class.deserialize_artifact_args([:foo, ["abc", "def"]])).to eq([:foo, ["abc", "def"], {}, nil])
    end

    it "preserves keyword arguments" do
      expect(described_class.deserialize_artifact_args([:foo, { ghi: "jkl" }])).to eq([:foo, [], { ghi: "jkl" }, nil])
    end

    it "restores an empty block" do
      expect(described_class.deserialize_artifact_args([:foo, :empty_block]))
        .to eq([:foo, [], {}, Homebrew::API::CaskStruct::EMPTY_BLOCK])
    end

    it "preserves positional and keyword arguments" do
      expect(described_class.deserialize_artifact_args([:foo, ["abc", "def"], { ghi: "jkl" }]))
        .to eq([:foo, ["abc", "def"], { ghi: "jkl" }, nil])
    end

    it "restores a block with positional arguments" do
      expect(described_class.deserialize_artifact_args([:foo, ["abc", "def"], :empty_block]))
        .to eq([:foo, ["abc", "def"], {}, Homebrew::API::CaskStruct::EMPTY_BLOCK])
    end

    it "restores a block with keyword arguments" do
      expect(described_class.deserialize_artifact_args([:foo, { ghi: "jkl" }, :empty_block]))
        .to eq([:foo, [], { ghi: "jkl" }, Homebrew::API::CaskStruct::EMPTY_BLOCK])
    end

    it "restores a block with both kinds of arguments" do
      expect(described_class.deserialize_artifact_args([:foo, ["abc", "def"], { ghi: "jkl" }, :empty_block]))
        .to eq([:foo, ["abc", "def"], { ghi: "jkl" }, Homebrew::API::CaskStruct::EMPTY_BLOCK])
    end

    it "rejects a block placeholder it does not know" do
      expect { described_class.deserialize_artifact_args([:foo, :unknown_block]) }
        .to raise_error(RuntimeError, "Invalid artifact args: [:foo, :unknown_block]")
    end
  end

  describe "::deserialize" do
    it "populates predicate fields to false when not specified" do
      hash = {
        "sha256"               => "abc123",
        "version"              => "1.0.0",
        "ruby_source_checksum" => { sha256: "def456" },
      }

      struct = described_class.deserialize(hash)

      Homebrew::API::CaskStruct::PREDICATES.each do |predicate|
        expect(struct.public_send(:"#{predicate}?")).to be false
      end
    end

    it "populates special predicate fields", :aggregate_failures do
      hash = {
        "auto_updates"         => true,
        "raw_caveats"          => "Some caveats",
        "conflicts_with_args"  => { cask: ["other-cask"] },
        "container_args"       => { type: :zip },
        "depends_on_args"      => { macos: ">= :big_sur" },
        "deprecate_args"       => { date: "2025-01-01", because: :unmaintained },
        "desc"                 => "A description",
        "disable_args"         => { date: "2025-01-01", because: :unmaintained },
        "homepage"             => "https://example.com",
        "sha256"               => "abc123",
        "version"              => "1.0.0",
        "ruby_source_checksum" => { sha256: "def456" },
      }

      struct = described_class.deserialize(hash)

      Homebrew::API::CaskStruct::PREDICATES.each do |predicate|
        expect(struct.public_send(:"#{predicate}?")).to be true
      end
    end

    it "allows a missing sha256 for casks with no checksum on this platform" do
      hash = {
        "version"              => "1.0.0",
        "ruby_source_checksum" => { sha256: "def456" },
      }

      struct = described_class.deserialize(hash)

      expect(struct.sha256).to be_nil
    end
  end

  describe "serialize/deserialize round-trip" do
    it "reconstructs an equivalent struct after serialize then deserialize" do
      original = described_class.new(
        auto_updates:         true,
        conflicts_with_args:  { cask: ["other-cask"] },
        container_args:       { nested: nil, type: :zip },
        depends_on_args:      { macos: ">= :big_sur" },
        deprecate_args:       { date: "2025-01-01", because: :unmaintained },
        desc:                 "A description",
        disable_args:         { date: "2025-01-01", because: :unmaintained },
        homepage:             "https://example.com",
        languages:            ["en"],
        names:                ["Test Cask"],
        raw_artifacts:        [[:app, ["#{HOMEBREW_CASK_APPDIR_PLACEHOLDER}/Test.app"], {}, nil]],
        raw_caveats:          "Some caveats",
        renames:              [["Old Name", "New Name"]],
        ruby_source_checksum: { sha256: "def456" },
        ruby_source_path:     "/path/to/source",
        sha256:               "abc123",
        tap_string:           "homebrew/cask",
        url_args:             ["https://example.com/file.dmg"],
        url_kwargs:           { user_agent: ":fake" },
        version:              "1.0.0",
      )

      serialized = original.serialize
      restored = described_class.deserialize(serialized)

      expect(restored).to eq(original)
    end
  end
end
