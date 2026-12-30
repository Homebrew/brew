# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/update-portable-ruby"

RSpec.describe Homebrew::DevCmd::UpdatePortableRuby do
  it_behaves_like "parseable arguments"

  it "prints the target package version without updating portable Ruby" do
    formula = instance_double(Formula, pkg_version: PkgVersion.parse("4.0.6_2"))
    allow(Formulary).to receive(:factory).with("portable-ruby").and_return(formula)

    expect { described_class.new(["--print-target-version"]).run }
      .to output("4.0.6_2\n").to_stdout
  end

  context "when updating portable Ruby" do
    sig { returns(Pathname) }
    let(:library_path) { mktmpdir }

    before do
      stub_const("HOMEBREW_LIBRARY_PATH", library_path)
      (library_path/"vendor").mkpath
      portable_ruby = formula("portable-ruby") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/portable-ruby-4.0.6.tar.gz"
        revision 2
        bottle do
          sha256 arm64_big_sur: "a" * 64
          sha256 x86_64_linux:  "b" * 64
        end
      end
      allow(Formulary).to receive(:factory).with("portable-ruby").and_return(portable_ruby)
      allow(Utils::BrewCommand).to receive(:run!)
      allow(Utils::PortableRuby).to receive(:sync_bundler_version!).with("4.0.6_2").and_return("4.0.3")
    end

    it "writes the package version and the Ruby version", :aggregate_failures do
      described_class.new([]).run

      expect((library_path/"vendor/portable-ruby-version").read).to eq("4.0.6_2\n")
      expect((library_path/".ruby-version").read).to eq("4.0.6\n")
    end

    it "writes the bottle tag and checksum of each platform", :aggregate_failures do
      described_class.new([]).run

      expect((library_path/"vendor/portable-ruby-arm64-darwin").read)
        .to eq("ruby_TAG=arm64_big_sur\nruby_SHA=#{"a" * 64}\n")
      expect((library_path/"vendor/portable-ruby-x86_64-linux").read)
        .to eq("ruby_TAG=x86_64_linux\nruby_SHA=#{"b" * 64}\n")
    end

    it "installs the new Ruby before syncing vendored gems and RBI files to its Bundler", :aggregate_failures do
      expect(Utils::BrewCommand).to receive(:run!).with("vendor-install", "ruby").ordered
      expect(Utils::BrewCommand).to receive(:run!)
        .with("vendor-gems", "--no-commit", "--update=--ruby,--bundler=4.0.3")
        .ordered
      expect(Utils::BrewCommand).to receive(:run!).with("typecheck", "--update").ordered

      described_class.new([]).run
    end
  end
end
