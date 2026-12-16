# typed: true
# frozen_string_literal: true

require "bundler"
require "tapioca/dsl"

require "sorbet/tapioca/compilers/cask/config"
require "yaml"

RSpec.describe "Tapioca Config", type: :system do
  let(:config) { YAML.load_file(File.join(__dir__, "../../../sorbet/tapioca/config.yml")) }

  describe "dependency exclusions" do
    let!(:exclusions) { config.dig("gem", "exclude") }

    let(:dependencies) do
      Bundler::Definition.build(
        HOMEBREW_LIBRARY_PATH/"Gemfile",
        HOMEBREW_LIBRARY_PATH/"Gemfile.lock",
        false,
      ).resolve.names
    end

    it "excludes only dependencies" do
      expect(exclusions - dependencies).to be_empty
    end
  end

  describe Tapioca::Compilers::CaskConfig do
    before do
      allow(Cask::Config).to receive(:defaults).and_return(
        languages:   [],
        appdir:      "~/.config/apps",
        appimagedir: "~/Applications",
        flatpakdir:  "~/.local/share/flatpak",
      )
    end

    it "includes accessors for default directories from other platforms" do
      file = RBI::File.new(strictness: "strong")
      pipeline = Tapioca::Dsl::Pipeline.new(
        requested_constants: [],
        requested_compilers: [described_class],
      )
      described_class.new(pipeline, file.root, Cask::Config).decorate

      output = Tapioca::DEFAULT_RBI_FORMATTER.print_file(file)
      expect(output).to include("def input_methoddir; end").and exclude("def flatpakdir; end")
    end
  end
end
