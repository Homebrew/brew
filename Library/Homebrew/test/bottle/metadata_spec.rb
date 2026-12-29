# typed: strict
# frozen_string_literal: true

require "bottle"
require "bottle_specification"

RSpec.describe Bottle do
  sig { returns(Bottle) }
  subject(:bottle) do
    described_class.new(nil, bottle_spec, Utils::Bottles::Tag.from_symbol(:arm64_golden_gate),
                        name: "pkgconf", pkg_version: PkgVersion.new(Version.new("1.2.3"), 0))
  end

  sig { returns(BottleSpecification) }
  let(:bottle_spec) do
    bottle_spec = BottleSpecification.new
    bottle_spec.root_url(HOMEBREW_BOTTLE_DEFAULT_DOMAIN)
    bottle_spec.sha256(cellar: :any_skip_relocation, arm64_golden_gate: "deadbeef" * 8)
    bottle_spec
  end

  sig { returns(Resource::BottleManifest) }
  def manifest_resource = bottle.github_packages_manifest_resource || raise("Expected a bottle manifest")

  before { allow(manifest_resource.downloader).to receive(:fetch) }

  sig { params(annotations: T::Hash[String, String]).void }
  def cache_manifest(annotations)
    write_test_file(manifest_resource.cached_download, { "manifests" => [{ "annotations" => {
      "org.opencontainers.image.ref.name" => "1.2.3.arm64_golden_gate",
      "sh.brew.bottle.digest"             => "deadbeef" * 8,
      **annotations,
    } }] }.to_json)
  end

  it "does not know its sizes or executables before its manifest is downloaded" do
    expect(bottle).to have_attributes(bottle_size: nil, installed_size: nil, path_exec_files: nil)
  end

  it "reads its sizes and executables from its downloaded manifest" do
    cache_manifest("sh.brew.bottle.size" => "1024", "sh.brew.bottle.installed_size" => "4096",
                   "sh.brew.path_exec_files" => "bin/pkgconf,bin/pkg-config")

    expect(bottle).to have_attributes(bottle_size: 1024, installed_size: 4096,
                                      path_exec_files: ["bin/pkgconf", "bin/pkg-config"])
  end

  describe "#total_size" do
    it "is the bottle size from the downloaded manifest" do
      cache_manifest("sh.brew.bottle.size" => "1024")

      expect(bottle.total_size).to eq(1024)
    end
  end

  describe "#built_cellar" do
    it "is the Cellar of the padded prefix the bottle was built in" do
      cache_manifest("sh.brew.tab" => { "built_prefix" => "/padded", "padded_prefix" => true }.to_json)

      expect(bottle.built_cellar).to eq("/padded/Cellar")
    end
  end

  describe "#skip_relocation?" do
    it "asks its specification with the tab from the downloaded manifest", :aggregate_failures do
      cache_manifest("sh.brew.tab" => { "homebrew_version" => "5.1.15" }.to_json)
      expect(bottle_spec).to receive(:skip_relocation?)
        .with(tag: bottle.tag, tab: have_attributes(homebrew_version: "5.1.15"))
        .and_call_original

      expect(bottle.skip_relocation?).to be(true)
    end
  end
end
