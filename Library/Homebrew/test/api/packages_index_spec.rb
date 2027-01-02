# typed: true
# frozen_string_literal: true

require "api"

RSpec.describe Homebrew::API::PackagesIndex do
  let(:cache_dir) { mktmpdir }
  let(:target) { cache_dir/"packages.arm64_test.jws.json" }
  let(:parsed) do
    {
      "formulae"             => {
        "foo" => { "desc" => "Foo formula", "stable_version" => "1.0.0" },
        "bar" => { "desc" => "Bar‑formula", "stable_version" => "0.4.0" },
      },
      "casks"                => {
        "foo" => { "desc" => "Foo cask", "version" => "2.0.0" },
      },
      "formula_aliases"      => { "foo-alias" => "foo" },
      "formula_tap_git_head" => "b871900717ccbb3508ca93fa56e128940b9bd371",
    }
  end
  let(:payload) { JSON.generate(parsed) }

  def write_index!
    target.write("{}")
    described_class.write!(target, payload:, parsed:, source_stat: target.stat)
  end

  def load_index
    described_class.load(target, payload:, source_stat: target.stat)
  end

  context "with a written index" do
    before { write_index! }

    let(:index) { load_index }

    it "loads the index" do
      expect(index).not_to be_nil
    end

    it "serves package hashes", :aggregate_failures do
      expect(index.formula_hash("foo")).to eq parsed.dig("formulae", "foo")
      expect(index.formula_hash("bar")).to eq parsed.dig("formulae", "bar")
      expect(index.cask_hash("foo")).to eq parsed.dig("casks", "foo")
      expect(index.formula_hash("missing")).to be_nil
    end

    it "parses each package once", :aggregate_failures do
      hash = index.formula_hash("foo")

      expect(hash).to be_frozen
      expect(index.formula_hash("foo")).to be hash
      expect(index.cask_hash("foo")).to eq parsed.dig("casks", "foo")
    end

    it "lists formulae and recognises cask names", :aggregate_failures do
      expect(index.formula_names).to eq %w[foo bar]
      expect(index.cask_name?("foo")).to be true
    end

    it "serves top-level metadata separately from the formulae", :aggregate_failures do
      expect(index.top_level_value("formula_aliases")).to eq parsed["formula_aliases"]
      expect(index.top_level_value("formula_tap_git_head")).to eq parsed["formula_tap_git_head"]
      expect(index.top_level_value("formulae")).to be_nil
    end
  end

  it "does not load an index whose source envelope changed" do
    write_index!
    FileUtils.touch target, mtime: target.stat.mtime + 1

    expect(load_index).to be_nil
  end

  it "does not load an index built for a different payload" do
    write_index!

    expect(described_class.load(target, payload: "#{payload} ", source_stat: target.stat)).to be_nil
  end

  it "names the entries of a section whose JSON includes any of some texts" do
    write_index!

    expect(load_index.names_including("formulae", ["0.4.0\"", "missing"])).to eq %w[bar]
  end

  context "when a recorded offset does not match the payload" do
    before do
      write_index!
      index_path = described_class.path_for(target)
      data = JSON.parse(index_path.read)
      data["formulae"]["foo"] = data["formulae"]["bar"]
      index_path.write(JSON.generate(data))
    end

    it "does not name entries" do
      expect(load_index.names_including("formulae", ["Foo"])).to be_nil
    end
  end

  context "when a recorded offset is not a number" do
    before do
      write_index!
      index_path = described_class.path_for(target)
      data = JSON.parse(index_path.read)
      data["formulae"]["foo"][0] = nil
      index_path.write(JSON.generate(data))
    end

    it "does not name entries" do
      expect(load_index.names_including("formulae", ["Foo"])).to be_nil
    end
  end

  context "when a recorded entry is cut short" do
    before do
      write_index!
      index_path = described_class.path_for(target)
      data = JSON.parse(index_path.read)
      data["formulae"]["bar"][1] = 0
      index_path.write(JSON.generate(data))
    end

    it "does not name entries" do
      expect(load_index.names_including("formulae", ["0.4.0\""])).to be_nil
    end

    it "raises on lookup" do
      expect { load_index.formula_hash("bar") }
        .to raise_error(Homebrew::API::PackagesIndex::Invalid, "index slice for bar does not parse")
    end
  end

  it "skips writing an index when the cache directory is missing", :aggregate_failures do
    missing_target = cache_dir/"missing/packages.arm64_test.jws.json"
    target.write("{}")

    expect { described_class.write!(missing_target, payload:, parsed:, source_stat: target.stat) }.not_to raise_error
    expect(described_class.path_for(missing_target)).not_to exist
  end

  context "when recorded offsets do not match the payload" do
    before do
      write_index!
      index_path = described_class.path_for(target)
      data = JSON.parse(index_path.read)
      data["formulae"]["foo"] = data["formulae"]["bar"]
      index_path.write(JSON.generate(data))
    end

    it "raises on lookup" do
      expect { load_index.formula_hash("foo") }.to raise_error(Homebrew::API::PackagesIndex::Invalid)
    end
  end

  context "with a matching key in another section" do
    before do
      write_index!
      index_path = described_class.path_for(target)
      data = JSON.parse(index_path.read)
      data["formulae"]["foo"] = data["casks"]["foo"]
      index_path.write(JSON.generate(data))
    end

    it "raises on a remapped lookup" do
      expect { load_index.formula_hash("foo") }.to raise_error(Homebrew::API::PackagesIndex::Invalid)
    end
  end

  context "when top-level spans do not tile the payload" do
    before do
      write_index!
      index_path = described_class.path_for(target)
      data = JSON.parse(index_path.read)
      data["top_level"]["formulae"][1] = data["payload_bytesize"] - data["top_level"]["formulae"][0] - 1
      index_path.write(JSON.generate(data))
    end

    it "does not load the index" do
      expect(load_index).to be_nil
    end
  end
end
