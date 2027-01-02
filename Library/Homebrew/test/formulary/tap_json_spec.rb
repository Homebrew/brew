# typed: strict
# frozen_string_literal: true

require "package_json"

RSpec.describe Formulary, :no_api do
  sig { returns(Pathname) }
  def path = CoreTap.instance.formula_dir/"d/demo.jsonc"

  sig { returns(Homebrew::PackageJSON::Data) }
  def recipe
    {
      "version"      => "1.0",
      "url"          => "https://example.org/demo.tar.gz",
      "sha256"       => "a" * 64,
      "depends_on"   => { "cmake" => "build" },
      "install"      => ["cmake", "cmake --build", "cmake --install"],
      "post_install" => [{ "run" => "bin/demo", "args" => ["--init"] }],
      "test"         => [{ "run" => "bin/demo", "args" => ["--version"], "output" => "1.0" }],
    }
  end

  it "ignores JSONC outside homebrew/core even in a trusted tap", :aggregate_failures, :trust_store do
    tap = Tap.fetch("thirdparty/tools")
    Homebrew::Trust.trust!(:tap, tap)
    file = write_test_file(tap.path/"Formula/demo.jsonc", JSON.generate(recipe))
    expect(tap.formula_file?("Formula/demo.jsonc")).to be(false)
    expect(tap.formula_files).not_to include(file)
    expect { described_class.from_path(file) }.to raise_error(FormulaUnreadableError, %r{homebrew/core})
    expect { described_class.factory("#{tap}/demo") }.to raise_error(FormulaUnavailableError)
  ensure
    FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"thirdparty"
  end

  it "ignores JSON manifests even if they contain a valid recipe", :aggregate_failures do
    manifest = write_test_file(path.sub_ext(".json"), JSON.generate(recipe))
    expect(CoreTap.instance.formula_files).not_to include(manifest)
    expect { described_class.factory("homebrew/core/demo") }.to raise_error(FormulaUnavailableError)
    expect { described_class.from_path(manifest) }.to raise_error(FormulaUnreadableError)
  end

  it "loads a JSONC formula with offline phases and no Ruby evaluation", :aggregate_failures do
    write_test_file(path, JSON.generate(recipe))
    ENV["HOMEBREW_DISABLE_LOAD_FORMULA"] = "1"
    formula = described_class.factory("homebrew/core/demo")
    expect(formula.version.to_s).to eq("1.0")
    expect(formula.deps.first&.name).to eq("cmake")
    expect(formula.post_install_steps.first&.fetch("args")).to eq(["--init"])
    expect(formula.test_defined?).to be(true)
    [:build, :postinstall, :test].each { |phase| expect(formula.network_access_allowed?(phase)).to be(false) }
  end

  it "loads a named JSONC definition with comments and trailing commas" do
    fields = JSON.generate(recipe).delete_prefix("{").delete_suffix("}")
    write_test_file(path, <<~JSONC)
      {
        // Package identity
        "name": "demo",
        /* Static fields */
        #{fields},
      }
    JSONC
    expect(described_class.factory("homebrew/core/demo").version.to_s).to eq("1.0")
  end

  it "rejects a JSONC name that differs from the filename" do
    file = write_test_file(path, JSON.generate(recipe.merge("name" => "other")))
    expect { described_class.from_path(file) }.to raise_error(FormulaUnreadableError, /filename/)
  end

  it "builds with the standard CMake arguments in order", :aggregate_failures do
    write_test_file(path, JSON.generate(recipe))
    formula = described_class.from_path(path)
    expect(formula).to receive(:system).with("cmake", "-S", ".", "-B", "build", *formula.std_cmake_args).ordered
    expect(formula).to receive(:system).with("cmake", "--build", "build").ordered
    expect(formula).to receive(:system).with("cmake", "--install", "build").ordered
    formula.install
  end

  it "checks test output from the installed executable" do
    write_test_file(path, JSON.generate(recipe))
    formula = described_class.from_path(path)
    write_test_file(formula.bin/"demo", "#!/bin/sh\necho wrong\n")
    (formula.bin/"demo").chmod(0755)
    expect { formula.test }.to raise_error(RuntimeError, /1\.0/)
  end

  it "rejects arbitrary commands at load time" do
    write_test_file(path, JSON.generate(recipe.merge("install" => ["sh -c true"])))
    expect { described_class.from_path(path) }.to raise_error(FormulaUnreadableError, /install/)
  end

  it "rejects paths outside the formula prefix" do
    write_test_file(path, JSON.generate(recipe.merge("test" => [{ "run" => "bin/../../sh" }])))
    expect { described_class.from_path(path) }.to raise_error(FormulaUnreadableError, /run/)
  end

  it "rejects duplicate fields" do
    write_test_file(path, '{"version":"1","version":"2"}')
    expect { described_class.from_path(path) }.to raise_error(FormulaUnreadableError, /duplicate/i)
  end

  it "loads an unambiguous formula alongside conflicting formats", :aggregate_failures do
    write_test_file(path, JSON.generate(recipe))
    write_test_file(path.sub_ext(".rb"), "")
    write_test_file(path.dirname/"different.jsonc", JSON.generate(recipe))
    expect(described_class.factory("homebrew/core/different").name).to eq("different")
    expect { described_class.factory("homebrew/core/demo") }.to raise_error(RuntimeError, /both Ruby and JSON/)
  end

  it "rejects malformed metadata and commands while loading", :aggregate_failures do
    [
      { "license" => {} }, { "revision" => -1 }, { "compatibility_version" => 1.5 }, { "version" => nil },
      { "depends_on" => [] }, { "depends_on" => { "../demo" => "build" } }, { "depends_on" => { "go" => true } },
      { "mirrors" => ["invalid"] }, { "post_install" => [{ "run" => "bin/demo", "args" => ["{{prefix}}"] }] },
      { "install" => [] }, { "test" => {} }, { "test" => [{ "run" => "bin/demo", "output" => false }] },
      { "post_install" => [{ "run" => "bin/demo", "stdin" => "ignored" }] }, { "bottle" => { "files" => {} } }
    ].each do |fields|
      described_class.clear_cache
      write_test_file(path, JSON.generate(recipe.merge(fields)))
      expect { described_class.from_path(path) }.to raise_error(FormulaUnreadableError), fields.inspect
    end
  end

  it "rejects invalid bottle tags, paths and digests", :aggregate_failures do
    file = { "cellar" => "any", "sha256" => "a" * 64 }
    [
      { "all" => file.except("sha256") }, { "unknown" => file }, { "all" => file.merge("cellar" => "any_shorter") },
      { "all" => file.merge("sha256" => "bad") }, { "all" => file.merge("cellar" => "relative") },
      { "sonoma" => file.merge("cellar" => "/../Cellar") }
    ].each do |files|
      described_class.clear_cache
      write_test_file(path, JSON.generate(recipe.merge("bottle" => { "files" => files })))
      expect { described_class.from_path(path) }.to raise_error(FormulaUnreadableError), files.inspect
    end
  end

  test_each_hash({
    ["configure", "make", "make install"]             => ["./configure", "make", "make install"],
    ["meson setup", "meson compile", "meson install"] => ["meson setup", "meson compile", "meson install"],
    ["go build"]                                      => ["go mod download", "go build"],
    ["cargo install"]                                 => ["cargo fetch", "cargo install"],
    ["zig build"]                                     => ["zig build --fetch=all", "zig build"],
  }) do |steps, commands|
    it "runs the fetch and install sequence for #{steps.first}" do
      stub_const("ENV", ENV.to_hash.extend(EnvActivation))
      ENV.activate_extensions!
      write_test_file(path, JSON.generate(recipe.merge("install" => steps)))
      formula = described_class.from_path(path)
      commands.each do |command|
        expect(formula).to receive(:system).with(*command.split, any_args).ordered
      end
      formula.fetch
      formula.install
    end
  end

  it "preserves revision, dependencies and absolute bottle cellars", :aggregate_failures do
    file = { "cellar" => "/opt/homebrew/Cellar", "sha256" => "b" * 64 }
    source = recipe.merge("revision" => 2, "depends_on" => { "zlib" => "runtime" },
                          "bottle" => { "files" => { "arm64_sonoma" => file } })
    write_test_file(path, JSON.generate(source))
    formula = described_class.from_path(path)
    expect(formula.revision).to eq(2)
    expect(formula.deps.map(&:name)).to eq(["zlib"])
    expect(formula.bottle_specification.checksums.first&.fetch("cellar")).to eq(file.fetch("cellar"))
  end

  it "reads a bottle stanza and omits it from the installed recipe", :aggregate_failures do
    bottle = { "files" => { "all" => { "cellar" => "any", "sha256" => "b" * 64 } } }
    source = JSON.generate(recipe.merge("bottle" => bottle))
    write_test_file(path, source)
    formula = described_class.from_path(path)
    expect(formula.bottle_specification.checksums.first&.fetch("digest").to_s).to eq("b" * 64)
    expect(JSON.parse(Utils::Bottles.without_bottle_stanza(source, "Demo", json: true))).to eq(recipe)
  end

  it "loads a JSONC recipe embedded in a bottle with Ruby loading disabled" do
    dir = mktmpdir
    write_test_file(dir/"demo/1.0/.brew/demo.jsonc", JSON.generate(recipe))
    archive = dir/"demo--1.0.all.bottle.tar.gz"
    system "tar", "-czf", archive.to_s, "-C", dir.to_s, "demo/1.0"
    ENV["HOMEBREW_DISABLE_LOAD_FORMULA"] = "1"
    expect(described_class.from_bottle(archive).version.to_s).to eq("1.0")
  end

  it "audits a sharded JSONC formula without parsing Ruby" do
    require "formula_auditor"

    write_test_file(path, JSON.generate(recipe.merge("url" => "https://example.org/demo-1.0.tar.gz")))
    auditor = Homebrew::FormulaAuditor.new(described_class.from_path(path))
    auditor.audit_file
    auditor.audit_text
    auditor.audit_specs
    expect(auditor.problems).to be_empty
  end
end
