# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/generate-internal-api"

RSpec.describe Homebrew::DevCmd::GenerateInternalApi do
  it_behaves_like "parseable arguments"

  it "adds each bottle's own manifest digest from the index its bottle block pins" do
    # Bottles for several tags can share a checksum.
    files = { arm64_sequoia: { "cellar" => ":any", "sha256" => "bottle-checksum" },
              arm64_sonoma:  { "cellar" => ":any", "sha256" => "bottle-checksum" } }
    manifest = instance_double(
      Resource::BottleManifest,
      downloaded_and_valid?:     true,
      platform_manifest_sha256s: { ["1.0.arm64_sequoia", "bottle-checksum"] => "sequoia-manifest-checksum",
                                   ["1.0.arm64_sonoma", "bottle-checksum"]  => "sonoma-manifest-checksum" },
    )
    allow(manifest).to receive(:image_ref) { |tag| "1.0.#{tag}" }
    formula = instance_double(
      Formula,
      name:                    "foo",
      to_hash_with_variations: { "bottle" => { "stable" => { "manifest_sha256" => "index-checksum",
                                                             "files"           => files } } },
      bottle_for_tag:          instance_double(Bottle, github_packages_manifest_resource: manifest),
    )
    allow(CoreTap).to receive(:instance).and_return(
      instance_double(CoreTap, installed?: true, formula_names: ["foo"], alias_table: {}, formula_renames: {},
                               git_head: "formula-head", tap_migrations: {}),
    )
    allow(CoreCaskTap).to receive(:instance).and_return(
      instance_double(CoreCaskTap, installed?: true, cask_files: [], cask_renames: {}, git_head: "cask-head",
                                   tap_migrations: {}),
    )
    allow(Formulary).to receive(:enable_factory_cache!)
    allow(Formula).to receive(:generating_hash!)
    allow(Cask::Cask).to receive(:generating_hash!)
    allow(Formulary).to receive(:factory).with("foo").and_return(formula)
    allow(Homebrew::API::Formula::FormulaStructGenerator).to receive(:generate_formula_struct_hash)
      .and_return(instance_double(Homebrew::API::FormulaStruct, serialize: {}))
    stub_const("OnSystem::VALID_OS_ARCH_TAGS", [Utils::Bottles::Tag.from_symbol(:arm64_sonoma)])

    mktmpdir { |path| path.cd { described_class.new(["--dry-run"]).run } }

    expect(files.transform_values { |file| file.fetch("manifest_sha256") })
      .to eq(arm64_sequoia: "sequoia-manifest-checksum", arm64_sonoma: "sonoma-manifest-checksum")
  end

  it "fails on a Homebrew/core bottle block that does not pin its manifest" do
    allow(CoreTap).to receive(:instance).and_return(instance_double(CoreTap, installed?:    true,
                                                                             formula_names: ["foo"]))
    allow(CoreCaskTap).to receive(:instance).and_return(instance_double(CoreCaskTap, installed?: true))
    allow(Formulary).to receive(:enable_factory_cache!)
    allow(Formula).to receive(:generating_hash!)
    allow(Cask::Cask).to receive(:generating_hash!)
    allow(Formulary).to receive(:factory).with("foo").and_return(
      instance_double(Formula, name:                    "foo",
                               to_hash_with_variations: { "bottle" => { "stable" => { "files" => {} } } }),
    )

    expect { mktmpdir { |path| path.cd { described_class.new(["--dry-run"]).run } } }
      .to raise_error(RuntimeError, /no `manifest_sha256`/).and output(/generating data for formula 'foo'/).to_stderr
  end

  describe "regenerating the internal API" do
    before do
      core_tap = instance_double(CoreTap, installed?: true, name: "homebrew/core", formula_names: ["foo"],
                                          alias_table: {}, formula_renames: {}, git_head: "formula-head",
                                          tap_migrations: {})
      cask_tap = instance_double(CoreCaskTap, installed?: true, name: "homebrew/cask", cask_files: [Pathname("c.rb")],
                                              cask_renames: {}, git_head: "cask-head", tap_migrations: {})
      bottle_tag = Utils::Bottles::Tag.from_symbol(:arm64_sonoma)

      allow(CoreTap).to receive(:instance).and_return(core_tap)
      allow(CoreCaskTap).to receive(:instance).and_return(cask_tap)
      allow(Formulary).to receive(:enable_factory_cache!)
      allow(Formula).to receive(:generating_hash!)
      allow(Cask::Cask).to receive(:generating_hash!)
      allow(Formulary).to receive(:factory).with("foo").and_return(
        instance_double(Formula, name: "foo", to_hash_with_variations: { "name" => "foo" }),
      )
      allow(Cask::CaskLoader).to receive(:from_path).with(Pathname("c.rb")).and_return(
        instance_double(Cask::Cask, token: "c", to_hash_with_variations: { "token" => "c" }),
      )
      allow(Homebrew::API).to receive(:download_executables_file_from_github_packages!) do |target|
        target.write "foo(1.0.0):foo-tool food\n"
        true
      end
      allow(Homebrew::API::Formula::FormulaStructGenerator).to receive(:generate_formula_struct_hash)
        .with({ "name" => "foo", "executables" => ["foo-tool", "food"] }, bottle_tag:)
        .and_return(
          instance_double(
            Homebrew::API::FormulaStruct,
            serialize: { "name" => "foo", "executables" => ["foo-tool", "food"] },
          ),
        )
      allow(Homebrew::API::Cask::CaskStructGenerator).to receive(:generate_cask_struct_hash)
        .with({ "token" => "c" }, bottle_tag:)
        .and_return(instance_double(Homebrew::API::CaskStruct, serialize: { "token" => "c" }))
      allow(Time).to receive(:now).and_return(Time.at(1_714_056_000))
      stub_const("HOMEBREW_VERSION", "4.2.18")
      stub_const("OnSystem::VALID_OS_ARCH_TAGS", [bottle_tag])
      allow(Cask::CaskLoader.from_path(Pathname("c.rb"))).to receive(:to_hash_with_variations)
        .and_return({ "token" => "old" }, { "token" => "c" })
      allow(Homebrew::API::Formula::FormulaStructGenerator).to receive(:generate_formula_struct_hash)
        .with({ "name" => "old", "executables" => ["foo-tool", "food"] }, bottle_tag:)
        .and_return(instance_double(Homebrew::API::FormulaStruct, serialize: { "name" => "old" }))
      allow(Homebrew::API::Cask::CaskStructGenerator).to receive(:generate_cask_struct_hash)
        .with({ "token" => "old" }, bottle_tag:)
        .and_return(instance_double(Homebrew::API::CaskStruct, serialize: { "token" => "old" }))
    end

    it "regenerates metadata and package data on every run", :aggregate_failures do
      expect(Formulary.factory("foo")).to receive(:to_hash_with_variations)
        .with(include_compiler_variations: true)
        .twice
        .and_return({ "name" => "old" }, { "name" => "foo" })

      mktmpdir do |path|
        path.cd { 2.times { described_class.new([]).run } }

        json = JSON.parse((path/"api/internal/packages.arm64_sonoma.json").read)
        expect(json["metadata"]).to eq({
          "homebrew_version" => "4.2.18",
          "bottle_tag"       => "arm64_sonoma",
          "generated_at"     => 1_714_056_000,
        })
        expect(json.dig("formulae", "foo", "executables")).to eq(["foo-tool", "food"])
        expect(json.dig("casks", "c", "token")).to eq("c")
      end
    end
  end
end
