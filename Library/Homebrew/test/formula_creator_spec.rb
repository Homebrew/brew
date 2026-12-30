# typed: strict
# frozen_string_literal: true

require "formula_creator"

RSpec.describe Homebrew::FormulaCreator do
  describe ".new", :aggregate_failures do
    tests = {
      "name from tarball URL":               {
        url:           "http://digit-labs.org/files/tools/synscan/releases/synscan-5.02.tar.gz",
        expected_name: "synscan",
      },
      "name from gitweb URL":                {
        url:           "http://www.codesrc.com/gitweb/index.cgi?p=libzipper.git;a=summary",
        expected_name: "libzipper",
      },
      "name/head from GitHub .git URL .git": {
        url:                    "https://github.com/Homebrew/brew.git",
        fetch:                  true,
        github_user_repository: ["Homebrew", "brew"],
        expected_name:          "brew",
        expected_head:          true,
      },
      "name from GitHub archive URL":        {
        url:                    "https://github.com/Homebrew/brew/archive/4.5.7.tar.gz",
        fetch:                  true,
        github_user_repository: ["Homebrew", "brew"],
        expected_name:          "brew",
      },
      "name from GitHub releases URL":       {
        url:                    "https://github.com/stella-emu/stella/releases/download/6.7/stella-6.7-src.tar.xz",
        fetch:                  true,
        github_user_repository: ["stella-emu", "stella"],
        expected_name:          "stella",
      },
      "name/url from GitHub latest release": {
        url:                    "https://github.com/buildpacks/pack",
        fetch:                  true,
        github_user_repository: ["buildpacks", "pack"],
        latest_release:         { "tag_name" => "v0.37.0" },
        expected_name:          "pack",
        expected_url:           "https://github.com/buildpacks/pack/archive/refs/tags/v0.37.0.tar.gz",
      },
      "name overrides GitHub URL":           {
        url:           "https://github.com/RooVetGit/Roo-Code",
        name:          "roo",
        expected_name: "roo",
      },
      "version overrides URL detect":        {
        url:              "https://github.com/mamedev/mame/archive/refs/tags/mame0289.tar.gz",
        version:          "0.289",
        expected_name:    "mame",
        expected_version: "0.289",
      },
      "tag version overrides URL version":   {
        url:                    "https://github.com/Wind4/vlmcsd",
        fetch:                  true,
        github_user_repository: ["Wind4", "vlmcsd"],
        latest_release:         { "tag_name" => "svn1113" },
        expected_name:          "vlmcsd",
        expected_version:       "svn1113",
      },
    }

    test_each(tests) do |(description, test)|
      context "with #{description}" do
        before do
          if test.fetch(:fetch, false)
            repository = test.fetch(:github_user_repository)
            allow(GitHub).to receive(:repository).with(*repository)
            if (release = test[:latest_release])
              allow(GitHub).to receive(:get_latest_release).with(*repository).and_return(release)
            end
          end
        end

        it "parses #{description}" do
          creator = described_class.new(url: test.fetch(:url), name: test[:name], version: test[:version],
                                        fetch: test.fetch(:fetch, false))
          version = test[:expected_version]
          expect(creator).to have_attributes({ name:    test.fetch(:expected_name),
                                               version: version ? eq(version) : be_null,
                                               head:    test.fetch(:expected_head, false) })
          expect(creator.url).to eq(test[:expected_url]) if test[:expected_url]
        end
      end
    end

    test_each(tests.select { |_, test| test[:latest_release] }) do |(description, test)|
      it "fetches the latest release for #{description}" do
        repository = test.fetch(:github_user_repository)
        allow(GitHub).to receive(:repository).with(*repository)
        expect(GitHub).to receive(:get_latest_release).with(*repository).and_return(test[:latest_release])
        described_class.new(url: test.fetch(:url), name: test[:name], version: test[:version], fetch: true)
      end
    end

    it "keeps the repository URL when GitHub has no latest release" do
      allow(GitHub).to receive(:repository).with("example", "foo")
      allow(GitHub).to receive(:get_latest_release).with("example", "foo")
                                                   .and_raise(GitHub::API::HTTPNotFoundError.new("Not Found"))
      creator = described_class.new(url: "https://github.com/example/foo", fetch: true)

      expect(creator).to have_attributes(url: "https://github.com/example/foo", version: be_null)
    end
  end

  describe "#write_formula!" do
    test_each(["98fmplayer", "foo..bar", "e-n-d", "foo bar"]) do |name|
      it "rejects the invalid formula name #{name.inspect}" do
        formula = described_class.new(url: "https://brew.sh/foo-0.1.tgz", name:)

        expect { formula.write_formula! }
          .to raise_error(SystemExit).and output(/Invalid formula name.*--set-name/m).to_stderr
      end
    end

    it "rejects a URL that has no version when none is given" do
      formula = described_class.new(url: "https://brew.sh/foo.tgz")

      expect { formula.write_formula! }
        .to raise_error(SystemExit).and output(/Version cannot be determined from URL.*--set-version/).to_stderr
    end

    it "rejects a download that is an HTML page" do
      page = write_test_file(mktmpdir/"foo-0.1.tgz", "\n<!DOCTYPE html>\n<html></html>\n")
      allow(Resource).to receive(:new).and_return(instance_double(Resource, url: nil, "owner=": nil, fetch: page))
      formula = described_class.new(url: "https://brew.sh/foo-0.1.tgz", fetch: true)

      expect { formula.write_formula! }.to raise_error(RuntimeError, "Downloaded URL is not archive")
    end

    it "writes the formula into the given tap" do
      tap = Tap.fetch("homebrew", "foo")
      formula = described_class.new(url: "https://brew.sh/bar-0.1.tgz", tap: tap.name)

      expect(formula.write_formula!).to eq(tap.new_formula_path("bar"))
    end

    context "when using the python template" do
      sig { params(core_formula_names: T::Array[String]).returns(String) }
      def python_formula(core_formula_names)
        allow(CoreTap.instance).to receive(:formula_names).and_return(core_formula_names)
        described_class.new(url: "https://brew.sh/foo-0.1.tgz", mode: :python).write_formula!.read
      end

      it "depends on the newest versioned Python formula" do
        expect(python_formula(%w[python@3.9 python@3.14 python-setuptools])).to include('depends_on "python@3.14"')
      end

      it "depends on the unversioned Python formula when there is no versioned one" do
        expect(python_formula(%w[python-setuptools])).to include('depends_on "python"')
      end
    end

    it "writes upstream metadata as literal Ruby strings" do
      allow(GitHub).to receive(:repository).with("example", "foo").and_return(
        "description" => 'A "quoted" description <%# metadata %>',
        "homepage"    => 'https://example.com/a"b',
        "license"     => { "spdx_id" => 'License "example"' },
      )
      formula = described_class.new(url: "https://github.com/example/foo.git", version: "1", fetch: true)

      expect(formula.write_formula!.read).to include(
        %Q(desc #{'A "quoted" description <%# metadata %>'.inspect}),
        %Q(homepage #{'https://example.com/a"b'.inspect}),
        %Q(license #{'License "example"'.inspect}),
      )
    end

    shared_examples "expected" do |mode, includes:, excludes:|
      sig { returns(Pathname) }
      subject(:formula) do
        described_class.new(url: "https://brew.sh/foo-0.1.tgz", mode:).write_formula!
      end

      it "writes a formula with valid syntax when using #{mode} template" do
        expect { Formulary.from_path(formula) }.not_to raise_error
      end

      specify "when using #{mode} template" do
        expect(formula).to be_a_file.and have_attributes(read: include(*includes).and(exclude(*excludes)))
      end
    end

    it_behaves_like "expected", :autotools,
                    includes: ["deny_network_access!", "std_configure_args", "unrecognized options"],
                    excludes: ['resource "']

    it_behaves_like "expected", :cabal,
                    includes: ["deny_network_access!", "std_cabal_v2_args", /"cabal".*"--only-download"/],
                    excludes: ["unrecognized options", 'resource "']

    it_behaves_like "expected", :cmake,
                    includes: ["deny_network_access!", "std_cmake_args"],
                    excludes: ["unrecognized options", 'resource "']

    it_behaves_like "expected", :crystal,
                    includes: ["deny_network_access!",
                               '"shards", "install", "--production", "--skip-postinstall"',
                               '"shards", "build", *std_shards_args'],
                    excludes: ["unrecognized options", 'resource "']

    it_behaves_like "expected", :go,
                    includes: ["deny_network_access!", "std_go_args", /"go".*"download"/],
                    excludes: ["unrecognized options", 'resource "']

    it_behaves_like "expected", :meson,
                    includes: ["deny_network_access!", "std_meson_args"],
                    excludes: ["unrecognized options", 'resource "']

    it_behaves_like "expected", :perl,
                    includes: ["deny_network_access!", "PERL5LIB", 'resource "'],
                    excludes: ["unrecognized options"]

    it_behaves_like "expected", :ruby,
                    includes: ["deny_network_access!", /"cache".*"--no-install"/, /"install".*"--local"/],
                    excludes: ["unrecognized options", 'resource "']

    it_behaves_like "expected", :rust,
                    includes: ["deny_network_access!",
                               '"cargo", "install", *std_cargo_args',
                               '"cargo", "fetch", *std_cargo_fetch_args'],
                    excludes: ["unrecognized options", 'resource "']

    it_behaves_like "expected", :zig,
                    includes: ["deny_network_access!", "std_zig_args", "--fetch"],
                    excludes: ["unrecognized options", 'resource "']

    it_behaves_like "expected", nil,
                    includes: ["deny_network_access!", "unrecognized options"],
                    excludes: ['resource "']
  end
end
