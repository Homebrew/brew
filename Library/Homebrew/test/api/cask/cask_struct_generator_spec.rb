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

    it "keeps architecture and formula requirements" do
      expect(described_class.process_depends_on(**depends_on_non_macos)).to eq({ arch: :intel, formula: ["foo"] })
    end

    it "accepts a bare Linux requirement" do
      expect(described_class.process_depends_on(linux: LinuxRequirement.new)).to eq({ linux: :any })
    end

    it "preserves exact macOS versions" do
      expect(described_class.process_depends_on(**depends_on_macos_equals)).to eq({ macos: [:sequoia] })
    end

    it "keeps the minimum macOS version" do
      expect(described_class.process_depends_on(**depends_on_macos_greater)).to eq({ macos: :sequoia })
    end

    it "accepts a bare macOS requirement" do
      expect(described_class.process_depends_on(**depends_on_macos_bare)).to eq({ macos: :any })
    end

    it "accepts an empty macOS requirement" do
      expect(described_class.process_depends_on(macos: {})).to eq({ macos: :any })
    end

    it "keeps the maximum macOS version" do
      expect(described_class.process_depends_on(**depends_on_maximum_macos)).to eq({ maximum_macos: :sequoia })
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
      tag:        nil,
      headers:    ["X-Foo: bar"],
    }
    expected_output = {
      user_agent: :fake,
      using:      :curl,
      header:     ["X-Foo: bar"],
    }
    output = described_class.process_url_specs(**input)
    expect(output).to eq expected_output
  end

  describe "::generate_cask_struct_hash" do
    let(:cask_args) do
      cask = Cask::Cask.new("example") do
        version "1.0"
        sha256 "67cdb8a02803ef37fdbf7e0be205863172e41a561ca446cd84f0d7ab35a99d94"
        url "https://brew.sh/example-1.0.zip"
        app "Example.app", target: "Renamed.app"
      end
      cask.to_hash_with_variations.deep_transform_keys(&:to_sym).merge(supported_platforms: [:arm64_sonoma])
    end

    it "keeps artifact options for every language" do
      language_variations = %w[en zh].map { |language| { languages: [language], default: language == "en" } }
      struct = described_class.generate_cask_struct_hash(**cask_args, language_variations:)

      expect(struct.language_variations.map { |variation| variation[:overrides] }).to eq([{}, {}])
    end

    it "applies the variation for the bottle tag" do
      variations = { sonoma: { version: "0.9" } }
      bottle_tag = Utils::Bottles::Tag.from_symbol(:sonoma)

      expect(described_class.generate_cask_struct_hash(**cask_args, variations:, bottle_tag:).version).to eq("0.9")
    end

    it "ignores the deprecated `verified` URL spec and unknown keys" do
      url_specs = { verified: "cdn.example.com/", foo: "bar", tag: "1.0" }
      struct = described_class.generate_cask_struct_hash(**cask_args, url_specs:, unknown: "key")

      expect(struct.url_kwargs).to eq({ tag: "1.0" })
    end

    it "ignores unknown `depends_on` keys" do
      struct = described_class.generate_cask_struct_hash(**cask_args, depends_on: { java: "8", cask: ["foo"] })

      expect(struct.depends_on_args).to eq({ cask: ["foo"] })
    end

    test_each([[:arm64_sonoma, false], [:sonoma, true]]) do |(tag, incompatible)|
      it "sets incompatible to #{incompatible} on #{tag}" do
        bottle_tag = Utils::Bottles::Tag.from_symbol(tag)

        expect(described_class.generate_cask_struct_hash(**cask_args, bottle_tag:).incompatible).to be(incompatible)
      end
    end
  end
end
