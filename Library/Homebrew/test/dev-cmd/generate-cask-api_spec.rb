# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/generate-cask-api"

RSpec.describe Homebrew::DevCmd::GenerateCaskApi do
  it_behaves_like "parseable arguments"

  describe "generated cask data" do
    before do
      allow(CoreCaskTap).to receive(:instance).and_return(
        instance_double(CoreCaskTap, installed?: true, name: "homebrew/cask",
                                    cask_files: [Pathname("c.rb")], cask_renames: {}, git_head: "cask-head",
                                    tap_migrations: {}),
      )
      allow(Cask::Cask).to receive(:generating_hash!)
      cask = instance_double(Cask::Cask, token: "c")
      allow(Cask::CaskLoader).to receive(:from_path).with(Pathname("c.rb")).and_return(cask)
      allow(cask).to receive(:to_hash_with_variations)
        .and_return({ "token" => "c", "desc" => "First" }, { "token" => "c", "desc" => "Updated" })
      stub_const("OnSystem::VALID_OS_ARCH_TAGS", [])
    end

    it "regenerates the data on every run" do
      mktmpdir.cd do
        2.times { described_class.new([]).run }

        expect(JSON.parse(Pathname("_data/cask/c.json").read).fetch("desc")).to eq("Updated")
      end
    end

    it "writes the internal cask API for each bottle tag" do
      bottle_tag = Utils::Bottles::Tag.from_symbol(:arm64_sonoma)
      stub_const("OnSystem::VALID_OS_ARCH_TAGS", [bottle_tag])
      allow(Homebrew::API::Cask::CaskStructGenerator).to receive(:generate_cask_struct_hash)
        .with({ "token" => "c", "desc" => "First" }, bottle_tag:)
        .and_return(instance_double(Homebrew::API::CaskStruct, serialize: { "token" => "c" }))

      mktmpdir.cd do
        described_class.new([]).run

        expect(JSON.parse(Pathname("api/internal/cask.arm64_sonoma.json").read)).to eq(
          "casks" => { "c" => { "token" => "c" } }, "renames" => {}, "tap_git_head" => "cask-head",
          "tap_migrations" => {}
        )
      end
    end
  end
end
