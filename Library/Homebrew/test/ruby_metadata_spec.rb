# typed: strict
# frozen_string_literal: true

require "formulary"
require "cask/cask_loader"

require "ruby_metadata"
require "formulary/from_prism_loader"

RSpec.describe Homebrew::RubyMetadata, :no_api do
  sig { returns(Pathname) }
  def path = CoreTap.instance.new_formula_path("demo")

  it "loads a native formula through the Prism loader without evaluating its source", :aggregate_failures do
    write_demo
    ENV["HOMEBREW_DISABLE_LOAD_FORMULA"] = "1"
    formula = Formulary::FromPrismLoader.new("demo", path, path.read, tap: CoreTap.instance).get_formula(:stable)

    expect(formula).to be_a(Formula)
    expect(formula).to have_attributes(path:, tap: CoreTap.instance, desc: "Demo")
    expect(formula.caveats).to be_nil
  end

  it "applies build flags to both stable and HEAD metadata", :aggregate_failures do
    source = <<~RUBY
      class Demo < Formula
        url "https://example.org/demo-1.tar.gz"
        head { url "https://example.org/demo.git", branch: "main" }
        option "with-extra"
      end
    RUBY
    loader = Formulary::FromPrismLoader.new("demo", path, source, tap: CoreTap.instance)
    [:stable, :head].each do |spec|
      expect(loader.get_formula(spec, flags: ["--with-extra"]).build.with?("extra")).to be(true)
    end
  end

  it "loads a native cask through the Prism loader with the supplied configuration", :cask do
    source = 'cask "demo" do; version "1"; postflight { raise "unexpected" }; end'
    config = Cask::Config.new(explicit: { appdir: mktmpdir })
    cask = Cask::CaskLoader::FromPrismLoader.new(source, tap: CoreCaskTap.instance).load(config:)

    expect(cask).to have_attributes(token: "demo", tap: CoreCaskTap.instance, config:, source:)
  end

  it "rejects unrelated Ruby declarations", :aggregate_failures do
    expect { described_class.formula_class("raise") }.to raise_error(ArgumentError, /single formula/)
    expect { described_class.formula_class("class Demo < Other; end") }.to raise_error(ArgumentError, /Formula/)
    expect { described_class.cask("raise") }.to raise_error(ArgumentError, /single cask/)
  end

  it "keeps nested literal values intact" do
    node = Prism.parse("[true, false, nil, 1.5]").value.statements.body.fetch(0)
    expect(described_class.literal(node)).to eq([true, false, nil, 1.5])
  end

  it "reports unreadable installed formulae during static inspection", :aggregate_failures do
    allow(Formula).to receive(:racks).and_return([HOMEBREW_CELLAR/"bad"])
    error = FormulaUnreadableError.new("bad", ArgumentError.new("dynamic metadata"))
    allow(Formulary).to receive(:from_rack).and_raise(error)
    Formulary.with_context(metadata_only: true) do
      expect { expect(Formula.installed).to be_empty }.to output(/dynamic metadata/).to_stderr
    end
  end

  it "propagates unreadable installed casks only during static inspection", :aggregate_failures do
    error = Cask::CaskUnreadableError.new("demo", "dynamic metadata")
    allow(Cask::CaskLoader).to receive(:load_prefer_installed).and_raise(error)
    expect(Cask::Caskroom.casks(tokens: ["demo"])).to be_empty
    Formulary.with_context(metadata_only: true) do
      expect { Cask::Caskroom.casks(tokens: ["demo"]) }.to raise_error(error)
    end
  end

  it "rejects extra top-level code before running it", :aggregate_failures do
    marker = mktmpdir/"executed"
    write_test_file(path, <<~RUBY)
      File.write(#{marker.to_s.inspect}, "unexpected")
      class Demo < Formula
        url "https://example.org/demo-1.0.tar.gz"
      end
    RUBY
    expect { Formulary.with_context(metadata_only: true) { Formulary.from_path(path) } }
      .to raise_error(FormulaUnreadableError, /metadata/)
    expect(marker).not_to exist
  end

  sig { void }
  def write_demo
    write_test_file(path, <<~RUBY)
      class Demo < Formula
        desc "Demo"
        homepage "https://example.org"
        url "https://example.org/demo-1.0.tar.gz"
        license any_of: ["MIT", "BSD-2-Clause"]
        revision 2

        bottle do
          manifest_sha256 "#{"a" * 64}"
          sha256 cellar: :any, all: "#{"b" * 64}"
        end

        depends_on "cmake" => :build
        patch :DATA
        patch :p0 do
          url "https://example.org/fix.patch"
          sha256 "#{"c" * 64}"
        end
        resource("example", :test) { url "https://example.org/test-1.0.tar.gz" }

        on_macos { depends_on "macdep" }
        on_linux { depends_on "linuxdep" }

        livecheck { skip "No releases" }
        service { run [opt_bin/"demo"] }

        def install = raise "real install"
        def post_install = raise "real post-install"
        def caveats = "Dynamic"

        test { raise "real test" }
      end
    RUBY
  end

  it "reads literal metadata, dependencies and bottles", :aggregate_failures do
    write_demo
    original = Formulary.from_path(path)
    Formulary.with_context(metadata_only: true) do
      formula = Formulary.from_path(path)
      expect(formula).to have_attributes(pkg_version: original.pkg_version, license: original.license)
      expect(formula.bottle_specification.manifest_sha256).to eq("a" * 64)
      expect(formula.deps.map(&:name)).to eq(original.deps.map(&:name))
      expect(formula.serialized_patches).to eq(original.serialized_patches)
      expect(formula.resource("example")).to have_attributes(url: "https://example.org/test-1.0.tar.gz", test?: true)
    end
  end

  it "selects a GoReleaser archive for the simulated CPU", :aggregate_failures do
    write_test_file(path, <<~RUBY)
      class Demo < Formula
        if Hardware::CPU.arm?
          url "https://example.org/arm-1.0.tar.gz"
        elsif Hardware::CPU.intel?
          url "https://example.org/intel-1.0.tar.gz"
        end
      end
    RUBY
    Formulary.with_context(metadata_only: true) do
      [:arm, :intel].each do |arch|
        Homebrew::SimulateSystem.with(arch:) { expect(Formulary.from_path(path).stable&.url).to include("/#{arch}-") }
      end
    end
  end

  it "reads compiler and bottle constraints alongside install helpers", :aggregate_failures do
    write_test_file(path, <<~RUBY)
      class Demo < Formula
        include Language::Python::Shebang

        url "https://example.org/demo-1.tar.gz"
        pour_bottle? only_if: :default_prefix
        fails_with :clang do
          build 1400
          cause "Unsupported C++"
        end

        def install_helper(arg)
          raise arg
        end
      end
    RUBY

    Formulary.with_context(metadata_only: true) do
      formula = Formulary.from_path(path)
      expect(formula.class.pour_bottle_only_if).to eq(:default_prefix)
      expect(formula.compiler_failures.first).to have_attributes(type: :clang, version: Version.new("1400"))
      expect(formula).not_to respond_to(:install_helper)
    end
  end

  it "reads multiline literals without calling private install helpers" do
    write_test_file(path, <<~RUBY)
      class Demo < Formula
        url "https://example.org/demo-1.tar.gz"
        keg_only <<~EOS
          used by other formulae
          on this platform
        EOS

        private

        def python3 = raise("do not call")
      end
    RUBY

    Formulary.with_context(metadata_only: true) do
      expect(Formulary.from_path(path).keg_only_reason.to_s).to include("other formulae\non this platform")
    end
  end

  it "reads HEAD compiler constraints separately from stable" do
    write_test_file(path, <<~RUBY)
      class Demo < Formula
        url "https://example.org/demo-1.tar.gz"
        head do
          url "https://example.org/demo.git", branch: "main"
          fails_with :clang
        end
      end
    RUBY
    Formulary.with_context(metadata_only: true) do
      expect(Formulary.from_path(path, :head).compiler_failures.map(&:type)).to eq([:clang])
    end
  end

  test_each_hash({ "1400" => %w[llvm clang], "1600" => %w[lld ld] }) do |version, names|
    it "selects the dependencies for Clang build #{version}" do
      allow(DevelopmentTools).to receive(:clang_build_version).and_return(Version.new(version))
      write_test_file(path, <<~RUBY)
        class Demo < Formula
          url "https://example.org/demo-1.tar.gz"
          depends_on "llvm" => :build if DevelopmentTools.clang_build_version <= 1400
          if DevelopmentTools.clang_build_version >= 1600
            depends_on "lld" => :build if DevelopmentTools.clang_build_version == 1600
            depends_on "ld" => :build
          else
            depends_on "clang" => :build if DevelopmentTools.clang_build_version < 1500
          end
        end
      RUBY

      Formulary.with_context(metadata_only: true) do
        expect(Formulary.from_path(path).deps.map(&:name)).to eq(names)
      end
    end
  end

  it "reads a build dependency with a versioned resource and literal checksum table", :aggregate_failures do
    write_test_file(path, <<~'RUBY')
      class Demo < Formula
        url "https://example.org/demo-1.0.tar.gz"
        resource "bootstrap" do
          checksums = { "arm" => "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" }
          version "1.2"
          on_macos do
            url "https://example.org/tool-#{version}.tar.gz"
            sha256 checksums["arm"]
          end
        end
      end
    RUBY
    Homebrew::SimulateSystem.with(os: :macos) do
      Formulary.with_context(metadata_only: true) do
        resource = Formulary.from_path(path).resource("bootstrap") || raise
        expect(resource.url).to eq("https://example.org/tool-1.2.tar.gz")
        expect(resource.checksum.to_s).to eq("a" * 64)
      end
    end
  end

  it "rejects dynamic resource lookups and interpolation without evaluating Ruby", :aggregate_failures do
    marker = mktmpdir/"unexpected"
    expression = "File.write(#{marker.to_s.inspect}, 'ran')"
    ["sha256 checksums[#{expression}]", "url \"https://example.org/\#{#{expression}}\""].each do |line|
      source = <<~RUBY
        class Demo < Formula
          url "https://example.org/demo-1.0.tar.gz"
          resource "bootstrap" do
            checksums = { "arm" => "digest" }
            #{line}
          end
        end
      RUBY
      expect { Formulary.with_context(metadata_only: true) { Formulary.from_contents("demo", path, source) } }
        .to raise_error(FormulaUnreadableError, /metadata/)
      expect(marker).not_to exist
    end
  end

  it "keeps actions out of metadata objects and separates the caches", :aggregate_failures do
    write_demo
    Formulary.with_context(metadata_only: true) do
      formula = Formulary.from_path(path)
      expect(formula.class.unavailable_metadata).to include("caveats" => nil, "service" => nil, "autobump" => nil)
      expect(formula).to be_test_defined
      expect(formula).to be_post_install_defined
      expect(formula.caveats).to be_nil
      expect { formula.install }.to raise_error(NotImplementedError)
    end
    expect(Formulary.from_path(path).caveats).to eq("Dynamic")
  end

  it "rejects dynamic values and unsupported calls without falling back to Ruby", :aggregate_failures do
    Formulary.with_context(metadata_only: true) do
      ['desc ENV.fetch("HOME")', "desc `echo hi`", 'self.desc "text"', "depends_on **{}", "unknown {}",
       'depends_on "bar" if DevelopmentTools.clang_build_version != 1000',
       "while false; end", "def deps = []", "include Dangerous", 'depends_on "foo" if ENV.fetch("ENABLE")',
       "def versioned_formula? = true", 'send(:desc, "hi")', 'bottle { system "false" }',
       'def self.version = "1"', "def install("].each do |line|
        source = "class Demo < Formula\nurl \"https://example.org/demo-1.0.tar.gz\"\n#{line}\nend"
        expect do
          Formulary.from_contents("demo", path, source)
        end.to raise_error(FormulaUnreadableError, /metadata/), line
      end
    end
  end

  it "uses only recognised cask substitutions", :aggregate_failures do
    source = <<~'RUBY'
      cask "demo" do
        arch arm: "arm", intel: "intel"
        os macos: "mac", linux: "linux"
        version "2.0.3,4,5"
        sha256 :no_check
        url "https://example.org/#{arch}/#{os}/#{version.major}/#{version.dots_to_underscores}/demo-#{version}.zip"
        name "#{version.minor}/#{version.major_minor}/#{version.major_minor_patch}/#{version.dots_to_hyphens}"
        name "#{version.no_dots}/#{version.csv.first}/#{version.csv.second}/#{version.csv.third}"
        app "Demo.app"
        binary "#{appdir}/Demo.app/Contents/MacOS/demo"
        postflight { raise "unexpected hook" }
        preflight_steps { raise "unexpected step" }
      end
    RUBY
    Formulary.with_context(metadata_only: true) do
      cask = Homebrew::SimulateSystem.with(os: :linux) { Cask::CaskLoader.from_content(source) }
      expect(cask.url.to_s).to match(%r{/(arm|intel)/linux/2/2_0_3,4,5/demo-2\.0\.3,4,5\.zip})
      expect(cask.name).to eq(["0/2.0/2.0.3/2-0-3,4,5", "203,4,5/2.0.3/4/5"])
      expect(cask.artifacts.map(&:class)).to include(Cask::Artifact::App, Cask::Artifact::Binary)
      expect { Cask::CaskLoader.from_content(source.sub("version.major", "version.to_s.upcase")) }
        .to raise_error(ArgumentError, /metadata/)
    end
  end

  it "rejects extra cask code, dynamic arguments and syntax errors", :aggregate_failures do
    Formulary.with_context(metadata_only: true) do
      ['raise; cask "demo" do; end', 'cask "demo" do; end; raise', 'cask ENV.fetch("HOME") do; end',
       'cask "demo" do; unknown {}; end',
       %Q(cask "demo" do; url "\#{raise}"; end), 'cask "demo" do'].each do |source|
        expect { Cask::CaskLoader.from_content(source) }.to raise_error(ArgumentError, /metadata/)
      end
    end
  end
end
