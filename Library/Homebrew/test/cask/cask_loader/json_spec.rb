# typed: strict
# frozen_string_literal: true

require "package_json"

RSpec.describe Cask::CaskLoader, :no_api do
  sig { returns(Pathname) }
  def path = CoreCaskTap.instance.cask_dir/"d/demo.jsonc"

  sig { returns(Homebrew::PackageJSON::Data) }
  def recipe
    {
      "version"    => "1.0",
      "sha256"     => "a" * 64,
      "url"        => "https://example.org/demo.zip",
      "desc"       => "A test cask",
      "name"       => ["Demo"],
      "depends_on" => { "macos" => {} },
      "artifacts"  => [{ "app" => ["Demo.app"] }, { "binary" => ["$APPDIR/Demo.app/Contents/MacOS/demo"] }],
    }
  end

  it "ignores JSONC outside homebrew/cask even in a trusted tap", :aggregate_failures, :trust_store do
    tap = Tap.fetch("thirdparty/tools")
    Homebrew::Trust.trust!(:tap, tap)
    file = write_test_file(tap.cask_dir/"demo.jsonc", JSON.generate(recipe))
    expect(tap.cask_file?("Casks/demo.jsonc")).to be(false)
    expect(tap.cask_files).not_to include(file)
    expect { described_class.from_path(file) }.to raise_error(Cask::CaskUnavailableError, %r{homebrew/cask})
    expect { described_class.load("#{tap}/demo") }.to raise_error(Cask::CaskUnavailableError)
  ensure
    FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"thirdparty"
  end

  it "ignores JSON manifests even if they contain valid cask fields", :aggregate_failures do
    manifest = write_test_file(path.sub_ext(".json"), JSON.generate(recipe))
    expect(CoreCaskTap.instance.cask_files).not_to include(manifest)
    expect { described_class.load("homebrew/cask/demo") }.to raise_error(Cask::CaskUnavailableError)
    expect { described_class.from_path(manifest) }.to raise_error(Cask::CaskUnavailableError)
  end

  it "loads a sharded JSONC cask as local tap source", :aggregate_failures do
    write_test_file(path, JSON.generate(recipe))
    cask = described_class.load("homebrew/cask/demo")

    expect(cask.tap).to eq(CoreCaskTap.instance)
    expect(cask.sourcefile_path).to eq(path)
    expect(cask).not_to be_loaded_from_api
    expect(cask.artifacts.map(&:class)).to eq([Cask::Artifact::App, Cask::Artifact::Binary])
    expect(cask.depends_on.macos).to be_a(MacOSRequirement)
    expect(described_class.load("demo").version.to_s).to eq("1.0")
  end

  it "loads a named JSONC definition with comments and trailing commas" do
    fields = JSON.generate(recipe).delete_prefix("{").delete_suffix("}")
    write_test_file(path, <<~JSONC)
      {
        // Package identity
        "token": "demo",
        /* Static fields */
        #{fields},
      }
    JSONC
    expect(described_class.load("homebrew/cask/demo").version.to_s).to eq("1.0")
  end

  it "rejects a JSONC token that differs from the filename" do
    file = write_test_file(path, JSON.generate(recipe.merge("token" => "other")))
    expect { described_class.from_path(file) }.to raise_error(Cask::CaskUnreadableError, /filename/)
  end

  it "rejects inline Ruby and unknown keys" do
    write_test_file(path, JSON.generate(recipe.merge("postflight" => "true")))
    expect { described_class.from_path(path) }.to raise_error(Cask::CaskUnreadableError, /postflight/)
  end

  it "rejects unsupported artifacts instead of ignoring them" do
    write_test_file(path, JSON.generate(recipe.merge("artifacts" => [{ "postflight" => nil }])))
    expect { described_class.from_path(path) }.to raise_error(Cask::CaskUnreadableError, /postflight/)
  end

  it "never evaluates non-object JSON as Ruby" do
    write_test_file(path, "[]")
    expect { described_class.from_path(path) }.to raise_error(Cask::CaskUnreadableError, /JSON object/)
  end

  it "rejects a second definition of the same token" do
    write_test_file(path, JSON.generate(recipe))
    write_test_file(path.sub_ext(".rb"), "")
    expect { described_class.load("homebrew/cask/demo") }.to raise_error(RuntimeError, /both Ruby and JSON/)
  end

  it "loads unrelated tokens even if another token is ambiguous", :aggregate_failures do
    write_test_file(path, JSON.generate(recipe))
    write_test_file(path.sub_ext(".rb"), "")
    write_test_file(path.dirname/"other.rb", 'cask "other" do; end')
    expect(described_class.load("homebrew/cask/other").token).to eq("other")
    expect(described_class.load("other").token).to eq("other")
  end

  it "rejects ambiguous tokens before generating API data" do
    require "dev-cmd/generate-cask-api"

    write_test_file(path, JSON.generate(recipe))
    write_test_file(path.sub_ext(".rb"), 'raise "evaluated Ruby"')
    allow(Cask::Cask).to receive(:generating_hash!)
    expect { Homebrew::DevCmd::GenerateCaskApi.new(["--dry-run"]).run }
      .to raise_error(RuntimeError, /both Ruby and JSON/)
  end

  it "rejects invalid JSONC syntax in tap files", :aggregate_failures do
    source = JSON.generate(recipe)
    [source.sub("Demo", 'Demo\q'), source.sub("Demo", "Demo\n"),
     source.delete_suffix("}"), %Q({"name":[],#{source.delete_prefix("{")})].each do |invalid|
      write_test_file(path, invalid)
      expect { described_class.from_path(path) }.to raise_error(Cask::CaskUnreadableError)
    end
  end

  it "rejects invalid field values before applying any stanzas", :aggregate_failures do
    [
      { "url" => "not a URL" }, { "homepage" => "example.com" }, { "version" => "1\n2" },
      { "version" => 1 }, { "version" => ".." }, { "desc" => "" }, { "homepage" => "" }, { "url" => false },
      { "depends_on" => { "formula" => [] } }, { "artifacts" => [{ "font" => ["dir//name.ttf"] }] },
      { "name" => [] }, { "name" => [nil] }, { "auto_updates" => "yes" }, { "sha256" => "bad" },
      { "depends_on" => { "macos" => {}, "linux" => {} } }, { "depends_on" => { "formula" => ["../foo"] } },
      { "depends_on" => { "cask" => "foo" } }, { "artifacts" => nil }, { "artifacts" => [{}] },
      { "artifacts" => [{ "zap" => [] }] }, { "artifacts" => [{ "app" => ["../Demo.app"] }] },
      { "artifacts" => [{ "binary" => ["a", "b"] }] }
    ].each do |fields|
      write_test_file(path, JSON.generate(recipe.merge(fields)))
      expect { described_class.from_path(path) }.to raise_error(Cask::CaskUnreadableError), fields.inspect
    end
  end

  it "accepts the sharded JSONC cask path during audit" do
    require "cask/audit"

    write_test_file(path, JSON.generate(recipe))
    auditor = Cask::Audit.new(described_class.from_path(path), only: ["cask_path"])
    auditor.run!
    expect(auditor.errors).to be_empty
  end
end
