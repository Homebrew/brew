# typed: true
# frozen_string_literal: true

require "api"

RSpec.describe Homebrew::API::FormulaStruct do
  describe "#serialize_bottle" do
    def build_formula_struct(checksums)
      Homebrew::API::FormulaStruct.new(
        desc:                 "sample formula",
        executables:          ["sample"],
        homepage:             "https://example.com",
        license:              "MIT",
        ruby_source_checksum: "abc123",
        stable_version:       "1.0.0",
        bottle_checksums:     checksums,
      )
    end

    let(:struct) do
      build_formula_struct([
        { cellar: :any, arm64_sequoia: "checksum1" },
        { cellar: :any_skip_relocation, sequoia: "checksum2" },
        { cellar: "/opt/homebrew/Cellar", arm64_sonoma: "checksum3" },
      ])
    end

    it "falls back to an earlier macOS tag", :needs_macos do
      expect(struct.serialize_bottle(bottle_tag: Utils::Bottles::Tag.from_symbol(:arm64_tahoe)))
        .to eq({ "bottle_tag" => :arm64_sequoia, "bottle_cellar" => :any, "bottle_checksum" => "checksum1" })
    end

    it "omits the tag of an exact match", :needs_macos do
      expect(struct.serialize_bottle(bottle_tag: Utils::Bottles::Tag.from_symbol(:arm64_sequoia)))
        .to eq({ "bottle_tag" => nil, "bottle_cellar" => :any, "bottle_checksum" => "checksum1" })
    end

    it "omits a relocatable cellar", :needs_macos do
      expect(struct.serialize_bottle(bottle_tag: Utils::Bottles::Tag.from_symbol(:sequoia)))
        .to eq({ "bottle_tag" => nil, "bottle_cellar" => nil, "bottle_checksum" => "checksum2" })
    end

    it "retains a custom cellar", :needs_macos do
      expect(struct.serialize_bottle(bottle_tag: Utils::Bottles::Tag.from_symbol(:arm64_sonoma))).to eq(
        {
          "bottle_tag"      => nil,
          "bottle_cellar"   => "/opt/homebrew/Cellar",
          "bottle_checksum" => "checksum3",
        },
      )
    end

    it "returns nil for an unsupported tag", :needs_macos do
      expect(struct.serialize_bottle(bottle_tag: Utils::Bottles::Tag.from_symbol(:x86_64_linux))).to be_nil
    end

    it "serializes a bottle's own manifest checksum when it has one", :needs_macos do
      struct = build_formula_struct([{ cellar: :any, manifest_sha256: "manifest1", arm64_sequoia: "checksum1" }])

      expect(struct.serialize_bottle(bottle_tag: Utils::Bottles::Tag.from_symbol(:arm64_sequoia))).to eq(
        {
          "bottle_tag"               => nil,
          "bottle_cellar"            => :any,
          "bottle_checksum"          => "checksum1",
          "bottle_manifest_checksum" => "manifest1",
        },
      )
    end

    it "serializes bottle with all tag" do
      all_struct = build_formula_struct([{ cellar: :any_skip_relocation, all: "checksum1" }])
      all_struct_result = {
        "bottle_tag"      => :all,
        "bottle_cellar"   => nil,
        "bottle_checksum" => "checksum1",
      }

      [:arm64_tahoe, :sequoia, :x86_64_linux].each do |tag_sym|
        bottle_tag = Utils::Bottles::Tag.from_symbol(tag_sym)
        expect(all_struct.serialize_bottle(bottle_tag: bottle_tag)).to eq(all_struct_result)
      end
    end
  end

  describe "::format_arg_pair" do
    specify(:aggregate_failures) do
      expect(described_class.format_arg_pair(["foo"], last: {})).to eq ["foo", {}]
      expect(described_class.format_arg_pair([{ "foo" => :build }], last: {}))
        .to eq [{ "foo" => :build }, {}]
      expect(described_class.format_arg_pair([{ "foo" => :build, since: :big_sur }], last: {}))
        .to eq [{ "foo" => :build, since: :big_sur }, {}]
      expect(described_class.format_arg_pair(["foo", { since: :big_sur }], last: {}))
        .to eq ["foo", { since: :big_sur }]

      expect(described_class.format_arg_pair([:foo], last: nil)).to eq [:foo, nil]
      expect(described_class.format_arg_pair([:foo, :bar], last: nil)).to eq [:foo, :bar]
    end

    it "rejects other numbers of elements when signatures are not checked", :integration_test do
      stdout, = ruby_script(TEST_FIXTURE_DIR/"scripts/api_format_arg_pair.rb", '["foo", "bar", "baz"]',
                            env: { "HOMEBREW_TEST_TMPDIR" => TEST_TMPDIR, "HOMEBREW_SORBET_RUNTIME" => nil })

      expect(stdout).to eq("Expected one or two elements, got [\"foo\", \"bar\", \"baz\"]\n")
    end
  end

  describe "#==" do
    it "is not equal to something that is not a formula struct" do
      struct = described_class.new(
        desc:                 "test",
        homepage:             "https://example.com",
        license:              "MIT",
        ruby_source_checksum: "abc123",
        stable_version:       "1.0.0",
      )

      expect(struct).not_to eq(struct.serialize)
    end
  end

  describe "predicate methods" do
    it "defaults all predicates to false when not set" do
      struct = described_class.new(
        desc:                 "test",
        homepage:             "https://example.com",
        license:              "MIT",
        ruby_source_checksum: "abc123",
        stable_version:       "1.0.0",
      )

      Homebrew::API::FormulaStruct::PREDICATES.each do |predicate|
        expect(struct.public_send(:"#{predicate}?")).to be(false),
                                                        "expected #{predicate}? to default to false"
      end
    end

    it "returns true when the corresponding _present field is set" do
      present_fields = Homebrew::API::FormulaStruct::PREDICATES.to_h do |predicate|
        [:"#{predicate}_present", true]
      end

      struct = described_class.new(
        desc:                 "test",
        homepage:             "https://example.com",
        license:              "MIT",
        ruby_source_checksum: "abc123",
        stable_version:       "1.0.0",
        **present_fields,
      )

      Homebrew::API::FormulaStruct::PREDICATES.each do |predicate|
        expect(struct.public_send(:"#{predicate}?")).to be(true),
                                                        "expected #{predicate}? to be true"
      end
    end
  end

  describe "::deserialize" do
    it "reconstructs a struct from a serialized hash with bottle info" do
      bottle_tag = Utils::Bottles::Tag.from_symbol(:arm64_sequoia)
      hash = {
        "desc"                 => "test formula",
        "executables"          => ["foo"],
        "homepage"             => "https://example.com",
        "license"              => "MIT",
        "ruby_source_checksum" => "abc123",
        "stable_version"       => "1.0.0",
        "bottle_checksum"      => "checksum1",
        "bottle_tag"           => ":arm64_sequoia",
        "bottle_cellar"        => ":any",
      }

      struct = described_class.deserialize(hash, bottle_tag:)

      expect(struct).to have_attributes(
        bottle?:          be(true),
        bottle_checksums: eq([{ cellar: :any, arm64_sequoia: "checksum1" }]),
        executables:      eq(["foo"]),
      )
    end

    it "passes a bottle's own manifest checksum on with its checksum" do
      hash = {
        "desc"                     => "test formula",
        "homepage"                 => "https://example.com",
        "license"                  => "MIT",
        "ruby_source_checksum"     => "abc123",
        "stable_version"           => "1.0.0",
        "bottle_checksum"          => "checksum1",
        "bottle_manifest_checksum" => "manifest1",
      }

      struct = described_class.deserialize(hash, bottle_tag: Utils::Bottles::Tag.from_symbol(:arm64_sequoia))

      expect(struct.bottle_checksums)
        .to eq([{ cellar: :any_skip_relocation, manifest_sha256: "manifest1", arm64_sequoia: "checksum1" }])
    end

    it "sets bottle_present to false when no bottle_checksum is present" do
      bottle_tag = Utils::Bottles::Tag.from_symbol(:arm64_sequoia)
      hash = {
        "desc"                 => "test formula",
        "homepage"             => "https://example.com",
        "license"              => "MIT",
        "ruby_source_checksum" => "abc123",
        "stable_version"       => "1.0.0",
      }

      struct = described_class.deserialize(hash, bottle_tag:)

      expect(struct).to have_attributes(bottle?: be(false), bottle_checksums: [])
    end

    it "sets predicate _present fields from _args presence" do
      bottle_tag = Utils::Bottles::Tag.from_symbol(:arm64_sequoia)
      hash = {
        "desc"                 => "test formula",
        "homepage"             => "https://example.com",
        "license"              => "MIT",
        "ruby_source_checksum" => "abc123",
        "stable_version"       => "1.0.0",
        "deprecate_args"       => { ":date" => "2025-01-01", ":because" => "discontinued" },
        "keg_only_args"        => [":versioned_formula"],
      }

      struct = described_class.deserialize(hash, bottle_tag:)

      expect(struct).to have_attributes(deprecate?: be(true), keg_only?: be(true), disable?: be(false))
    end

    it "formats _url_args into [String, Hash] pairs" do
      bottle_tag = Utils::Bottles::Tag.from_symbol(:arm64_sequoia)
      hash = {
        "desc"                 => "test formula",
        "homepage"             => "https://example.com",
        "license"              => "MIT",
        "ruby_source_checksum" => "abc123",
        "stable_version"       => "1.0.0",
        "stable_url_args"      => ["https://example.com/foo-1.0.tar.gz"],
      }

      struct = described_class.deserialize(hash, bottle_tag:)

      expect(struct).to have_attributes(
        stable?:         be(true),
        stable_url_args: eq(["https://example.com/foo-1.0.tar.gz", {}]),
      )
    end

    it "formats uses_from_macos into arg pairs" do
      bottle_tag = Utils::Bottles::Tag.from_symbol(:arm64_sequoia)
      hash = {
        "desc"                   => "test formula",
        "homepage"               => "https://example.com",
        "license"                => "MIT",
        "ruby_source_checksum"   => "abc123",
        "stable_version"         => "1.0.0",
        "stable_url_args"        => ["https://example.com/foo-1.0.tar.gz"],
        "stable_uses_from_macos" => [["zlib"]],
      }

      struct = described_class.deserialize(hash, bottle_tag:)

      expect(struct.stable_uses_from_macos).to eq([["zlib", {}]])
    end

    it "formats service_args into arg pairs" do
      bottle_tag = Utils::Bottles::Tag.from_symbol(:arm64_sequoia)
      hash = {
        "desc"                 => "test formula",
        "homepage"             => "https://example.com",
        "license"              => "MIT",
        "ruby_source_checksum" => "abc123",
        "stable_version"       => "1.0.0",
        "service_args"         => [[":run_type", ":immediate"]],
      }

      struct = described_class.deserialize(hash, bottle_tag:)

      expect(struct).to have_attributes(service?: be(true), service_args: eq([[:run_type, :immediate]]))
    end

    context "with only a service name or run command" do
      def deserialize_service(fields)
        described_class.deserialize({
          "desc"                 => "test formula",
          "homepage"             => "https://example.com",
          "license"              => "MIT",
          "ruby_source_checksum" => "abc123",
          "stable_version"       => "1.0.0",
          **fields,
        })
      end

      it "recognises a named service" do
        expect(deserialize_service("service_name_args" => { ":macos" => "org.example.foo" }))
          .to have_attributes(service?: true, service_name?: true)
      end

      it "recognises a service with a run command" do
        expect(deserialize_service("service_run_args" => ["foo"]))
          .to have_attributes(service?: true, service_run?: true)
      end

      it "recognises a service with a platform-specific run command" do
        expect(deserialize_service("service_run_kwargs" => { ":linux" => "foo" }))
          .to have_attributes(service?: true, service_run?: true)
      end
    end

    it "formats conflicts into arg pairs" do
      bottle_tag = Utils::Bottles::Tag.from_symbol(:arm64_sequoia)
      hash = {
        "desc"                 => "test formula",
        "homepage"             => "https://example.com",
        "license"              => "MIT",
        "ruby_source_checksum" => "abc123",
        "stable_version"       => "1.0.0",
        "conflicts"            => [["other-formula"]],
      }

      struct = described_class.deserialize(hash, bottle_tag:)

      expect(struct.conflicts).to eq([["other-formula", {}]])
    end
  end

  describe "serialize/deserialize round-trip" do
    it "reconstructs an equivalent struct after serialize then deserialize" do
      bottle_tag = Utils::Bottles::Tag.from_symbol(:arm64_sequoia)

      original = described_class.new(
        desc:                   "round-trip test",
        homepage:               "https://example.com",
        license:                "MIT",
        ruby_source_checksum:   "abc123",
        stable_version:         "1.0.0",
        stable_url_args:        ["https://example.com/foo-1.0.tar.gz", {}],
        stable_dependencies:    ["dep1", { "dep2" => :build }],
        executables:            ["foo"],
        stable_uses_from_macos: [["zlib", {}]],
        bottle_checksums:       [{ cellar: :any, arm64_sequoia: "checksum1" }],
        conflicts:              [["other-formula", {}]],
        revision:               2,
        aliases:                ["foo-alias"],
        post_install_defined:   true,
      )

      serialized = original.serialize(bottle_tag:)
      restored = described_class.deserialize(serialized, bottle_tag:)

      expect(restored).to eq(original)
    end

    it "preserves tagged dependencies after serialize then deserialize" do
      original = described_class.new(
        desc:                 "tagged dependencies",
        homepage:             "https://example.com",
        license:              "MIT",
        ruby_source_checksum: "abc123",
        stable_version:       "1.0.0",
        stable_dependencies:  ["dep1", { "dep2" => :no_linkage }, { "dep3" => [:test, :no_linkage] }],
      )

      restored = described_class.deserialize(original.serialize)

      expect(restored.stable_dependencies).to eq(original.stable_dependencies)
    end

    it "serializes post-install steps" do
      original = described_class.new(
        desc:                 "install steps test",
        homepage:             "https://example.com",
        license:              "MIT",
        ruby_source_checksum: "abc123",
        stable_version:       "1.0.0",
        post_install_steps:   [
          { "type" => "mkdir_p", "path" => { "base" => "var", "path" => "log/foo" } },
        ],
      )

      serialized = original.serialize(bottle_tag: Utils::Bottles::Tag.from_symbol(:arm64_sequoia))
      restored = described_class.deserialize(serialized, bottle_tag: Utils::Bottles::Tag.from_symbol(:arm64_sequoia))

      expect(restored.post_install_steps).to eq(original.post_install_steps)
    end
  end

  describe "::from_hash" do
    it "does not replace home placeholders inside prefix placeholders" do
      original = described_class.from_hash(
        "desc"                 => "caveats replace test",
        "homepage"             => "https://example.com",
        "license"              => "MIT",
        "ruby_source_checksum" => "abc123",
        "stable_version"       => "1.0.0",
        "caveats"              => "unix://$HOMEBREW_PREFIX",
      )

      expect(original.caveats).to eq(
        "unix://#{HOMEBREW_PREFIX}",
      )
    end
  end
end
