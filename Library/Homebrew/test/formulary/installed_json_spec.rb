# typed: strict
# frozen_string_literal: true

require "formulary"
require "formulary/installed_json"

RSpec.describe Formulary, :no_api do
  sig { returns(Pathname) }
  let(:path) { HOMEBREW_CELLAR/"demo/1.0_1/.brew/demo.json" }

  sig { returns(Formula) }
  let(:original) do
    file = write_test_file(CoreTap.instance.new_formula_path("demo"), <<~'EOS')
      class Demo < Formula
        desc "An example"
        homepage "https://example.org"
        url "https://example.org/demo-1.0.tar.gz"
        head "https://example.org/demo.git", branch: "main"
        revision 1
        compatibility_version 2
        license "MIT"
        keg_only :versioned_formula
        preserve_rpath
        depends_on "bar"
        depends_on "extra" => :optional
        depends_on :macos
        conflicts_with "other", because: "both install demo"

        post_install_steps do
          mkdir_p "demo", base: :var
        end

        service do
          name macos: "org.example.demo", linux: "demo"
          run [opt_bin/"demo", "--start"]
          keep_alive true
          run_at_load false
        end

        def caveats
          "See #{opt_bin}"
        end

        def install
          raise "build code"
        end

        test do
          raise "test code"
        end
      end
    EOS
    described_class.from_path(file)
  end

  sig { returns(Formula) }
  def load_installed
    write_test_file(path, Formulary::InstalledJSON.generate(original))
    write_test_file(path.dirname.parent/AbstractTab::FILENAME, { source: { tap: "homebrew/core" } }.to_json)
    described_class.from_keg(Keg.new(path.dirname.parent))
  end

  it "defers interrupts while replacing the installed recipe" do
    write_test_file(path.sub_ext(".rb"), original.path.read)
    keg = Keg.new(path.dirname.parent)

    expect(Utils::Interrupts).to receive(:ignore).and_call_original
    Formulary::InstalledJSON.store(original, keg)
  end

  it "removes the new snapshot if the original cannot be removed", :aggregate_failures do
    source = write_test_file(path.sub_ext(".rb"), original.path.read)
    directory = source.dirname
    keg = Keg.new(directory.parent)
    allow(keg).to receive(:/).with(".brew").and_return(directory)
    allow(directory).to receive(:/).and_call_original
    allow(directory).to receive(:/).with("demo.rb").and_return(source)
    allow(source).to receive(:unlink).and_raise(Errno::EACCES)

    expect { Formulary::InstalledJSON.store(original, keg) }.to raise_error(Errno::EACCES)
    expect(source).to exist
    expect(path).not_to exist
  end

  it "reuses a valid snapshot when bottling an existing installation" do
    write_test_file(path, Formulary::InstalledJSON.generate(original))
    expect(Formulary::InstalledJSON.store(original, Keg.new(path.dirname.parent))).to eq(path)
  end

  it "loads installed metadata independently of the current formula and API", :aggregate_failures do
    installed = load_installed
    expect(installed).to have_attributes(pkg_version: original.pkg_version, path:, license: "MIT",
                                         compatibility_version: 2)
    expect(installed.conflicts).to contain_exactly(have_attributes(name: "other", reason: "both install demo"))
    expect(installed).not_to be_loaded_from_api
    expect(installed.keg_only?).to be(true)
    expect(installed.preserve_rpath?).to be(true)
    expect(installed.deps.map(&:name)).to eq(original.deps.map(&:name))
    expect(installed.caveats).to eq(original.caveats)
    expect(installed.service.to_hash.to_json).to eq(original.service.to_hash.to_json)
    expect(installed.post_install_steps).to eq(original.post_install_steps)
  end

  it "preserves a service that should not run at load" do
    expect(load_installed.service.to_plist).to eq(original.service.to_plist)
  end

  it "enables an optional dependency only when requested by the caller", :aggregate_failures do
    contents = Formulary::InstalledJSON.generate(original)
    default = described_class.from_contents("demo", path, contents, from_metadata: true)
    enabled = described_class.from_contents("demo", path, contents, flags: ["--with-extra"], from_metadata: true)

    expect(default.build.with?("extra")).to be(false)
    expect(enabled.build.with?("extra")).to be(true)
    expect(enabled.class.head.build.with?("extra")).to be(true)
  end

  it "stores only the stable requirements" do
    installed = load_installed
    expect(JSON.parse(path.read).fetch("requirements")).to eq(JSON.parse(installed.serialized_requirements.to_json))
  end

  it "resolves the stable tap recipe for tests when the keg contains only metadata" do
    load_installed
    resolved = described_class.resolve_from_path(original.path)
    expect(resolved).to have_attributes(active_spec_sym: :stable, test_defined?: true, build: be_a(Tab))
  end

  it "rejects a HEAD snapshot" do
    head = described_class.from_path(original.path, :head)
    expect { Formulary::InstalledJSON.generate(head) }.to raise_error(ArgumentError, /Cannot store HEAD/)
  end

  it "rejects a snapshot that would discard a Ruby post-install hook" do
    recipe = formula do
      T.bind(self, T.class_of(Formula))
      url "https://example.org/demo-1.0.tar.gz"

      sig { void }
      def post_install
        raise "unexpected post-install"
      end
    end
    expect { Formulary::InstalledJSON.generate(recipe) }.to raise_error(ArgumentError, /Ruby post-install hooks/)
  end

  it "omits Ruby code, installation state and build paths", :aggregate_failures do
    installed = load_installed
    expect(path.read).not_to match(/build code|test code|linked_keg|#{Regexp.escape(HOMEBREW_PREFIX.to_s)}/)
    expect(installed).not_to be_test_defined
    expect { installed.install }.to raise_error(NotImplementedError)
  end

  it "rejects installed metadata in a tap" do
    source = write_test_file(CoreTap.instance.new_formula_path("demo").sub_ext(".json"),
                             Formulary::InstalledJSON.generate(original))
    expect { described_class.from_path(source) }.to raise_error(FormulaUnreadableError, /installed formula snapshot/)
  end

  it "reports a missing required field as an unreadable formula" do
    data = { installed_formula: 1, name: "demo" }
    expect { described_class.from_contents("demo", path, data.to_json, from_metadata: true) }
      .to raise_error(FormulaUnreadableError, /key not found: "url"/)
  end

  it "rejects an unknown format, mismatched identity or extra keys", :aggregate_failures do
    data = JSON.parse(Formulary::InstalledJSON.generate(original))
    [{ "installed_formula" => 2 }, { "name" => "other" }, { "service_args" => [["eval", "raise"]] }].each do |fields|
      expect { described_class.from_contents("demo", path, data.merge(fields).to_json, from_metadata: true) }
        .to raise_error(FormulaUnreadableError)
    end
  end
end
