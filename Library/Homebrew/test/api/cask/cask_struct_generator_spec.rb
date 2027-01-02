# typed: true
# frozen_string_literal: true

require "api"

RSpec.describe Homebrew::API::Cask::CaskStructGenerator do
  describe ":process_depends_on" do
    let(:depends_on_non_macos) do
      {
        arch:    [{ type: :intel, bits: 64 }],
        formula: ["foo"],
      }
    end
    let(:depends_on_macos_equals) { { macos: { :== => ["15"] } } }
    let(:depends_on_macos_greater) { { macos: MacOSRequirement.new([:sequoia], comparator: ">=") } }
    let(:depends_on_macos_bare) { { macos: MacOSRequirement.new([]) } }
    let(:depends_on_maximum_macos) { { maximum_macos: MacOSRequirement.new([:sequoia], comparator: "<=") } }

    specify :aggregate_failures do
      expect(described_class.process_depends_on(depends_on_non_macos)).to eq({ arch: :intel, formula: ["foo"] })
      expect(described_class.process_depends_on({ linux: LinuxRequirement.new })).to eq({ linux: :any })
      expect(described_class.process_depends_on(depends_on_macos_equals)).to eq({ macos: [:sequoia] })
      expect(described_class.process_depends_on(depends_on_macos_greater)).to eq({ macos: :sequoia })
      expect(described_class.process_depends_on(depends_on_macos_bare)).to eq({ macos: :any })
      expect(described_class.process_depends_on({ macos: {} })).to eq({ macos: :any })
      expect(described_class.process_depends_on(depends_on_maximum_macos)).to eq({ maximum_macos: :sequoia })
    end

    it "treats architectures other than Intel as arm64" do
      expect(described_class.process_depends_on({ arch: [{ type: :arm, bits: 64 }] })).to eq({ arch: :arm64 })
    end

    it "spells out macOS comparators that have no symbol form" do
      expect(described_class.process_depends_on({ macos: { :> => ["14"] } })).to eq({ macos: "> :sonoma" })
    end

    it "drops a macOS comparison with an unknown version" do
      expect(described_class.process_depends_on({ macos: { :> => ["1"] } })).to eq({})
    end
  end

  specify "::process_artifacts" do
    input = [
      { preflight: nil },
      { pkg:        ["arg1", "arg2"] },
      { uninstall:  ["arg1", "arg2", { kwarg1: "value1" }] },
      { stage_only: [{ kwarg1: "value1" }] },
      {
        target:         "$HOMEBREW_PREFIX/share/zsh/site-functions/_foo",
        zsh_completion: ["$APPDIR/Foo.app/Contents/Resources/completions/zsh/_foo"],
      },
      {
        zsh_completion: ["$APPDIR/Bar.app/Contents/Resources/completions/zsh/_bar"],
        target:         "$HOMEBREW_PREFIX/share/zsh/site-functions/_bar",
      },
      {
        target: "/Applications/Bar.app",
        app:    ["Foo.app", { target: "Bar.app" }],
      },
    ]
    expected_output = [
      [:preflight, [], {}, Homebrew::API::CaskStruct::EMPTY_BLOCK],
      [:pkg, ["arg1", "arg2"], {}, nil],
      [:uninstall, ["arg1", "arg2"], { kwarg1: "value1" }, nil],
      [:stage_only, [], { kwarg1: "value1" }, nil],
      [:zsh_completion, ["$APPDIR/Foo.app/Contents/Resources/completions/zsh/_foo"], {}, nil],
      [:zsh_completion, ["$APPDIR/Bar.app/Contents/Resources/completions/zsh/_bar"], {}, nil],
      [:app, ["Foo.app"], { target: "Bar.app" }, nil],
    ]
    output = described_class.process_artifacts(input)
    expect(output).to eq expected_output
  end

  it "rejects unknown artifact keys" do
    input = [
      { system: ["/usr/bin/true"] },
      { instance_eval: ["raise 'unexpected dispatch'"] },
    ]

    expect(described_class.process_artifacts(input)).to be_empty
  end

  it "rejects artifacts without a DSL key" do
    expect(described_class.process_artifacts([{ target: "/Applications/Foo.app" }])).to be_empty
  end

  specify "::process_url_specs" do
    input = {
      user_agent: ":fake",
      using:      "curl",
      foo:        nil,
      bar:        "baz",
    }
    expected_output = {
      user_agent: :fake,
      using:      :curl,
      bar:        "baz",
    }
    output = described_class.process_url_specs(input)
    expect(output).to eq expected_output
  end

  it "drops the deprecated verified URL spec from existing metadata" do
    output = described_class.process_url_specs({ verified: "cdn.example.com/", bar: "baz" })
    expect(output).to eq({ bar: "baz" })
  end

  describe "::generate_cask_struct_hash" do
    let(:hash) do
      cask = Cask::Cask.new("example") do
        version "1.0"
        sha256 "67cdb8a02803ef37fdbf7e0be205863172e41a561ca446cd84f0d7ab35a99d94"
        url "https://brew.sh/example-1.0.zip"
        app "Example.app"
      end
      cask.to_hash_with_variations.merge("supported_platforms" => [:arm64_sonoma])
    end

    test_each([[:arm64_sonoma, false], [:sonoma, true]]) do |(tag, incompatible)|
      it "sets incompatible to #{incompatible} on #{tag}" do
        struct = described_class.generate_cask_struct_hash(hash, bottle_tag: Utils::Bottles::Tag.from_symbol(tag))

        expect(struct.incompatible).to be(incompatible)
      end
    end

    it "symbolises a checksum that is not checked" do
      expect(described_class.generate_cask_struct_hash(hash.merge("sha256" => "no_check")).sha256).to eq(:no_check)
    end

    it "keeps a container's nested path beside its symbolised type" do
      struct = described_class.generate_cask_struct_hash(
        hash.merge("container" => { "nested" => "Example.dmg", "type" => "zip" }),
      )

      expect(struct.container_args).to eq({ nested: "Example.dmg", type: :zip })
    end
  end
end
