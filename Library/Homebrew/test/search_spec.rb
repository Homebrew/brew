# typed: true
# frozen_string_literal: true

require "search"
require "descriptions"
require "cmd/desc"

RSpec.describe Homebrew::Search do
  describe "#query_regexp" do
    it "correctly parses a regex query" do
      expect(described_class.query_regexp("/^query$/")).to eq(/^query$/)
    end

    it "returns the original string if it is not a regex query" do
      expect(described_class.query_regexp("query")).to eq("query")
    end

    it "raises an error if the query is an invalid regex" do
      expect { described_class.query_regexp("/+/") }.to raise_error(/not a valid regex/)
    end
  end

  describe "#search" do
    let(:collection) { ["with-dashes", "with@alpha", "with+plus"] }

    context "when given a block" do
      let(:collection) { [["with-dashes", "withdashes"]] }

      it "searches by the selected argument", :aggregate_failures do
        expect(described_class.search(collection, /withdashes/) { |_, short_name| short_name }).not_to be_empty
        expect(described_class.search(collection, /withdashes/) { |long_name, _| long_name }).to be_empty
      end
    end

    context "when given a regex" do
      it "does not simplify strings" do
        expect(described_class.search(collection, /with-dashes/)).to eq ["with-dashes"]
      end
    end

    context "when given a string" do
      it "simplifies both the query and searched strings" do
        expect(described_class.search(collection, "with dashes")).to eq ["with-dashes"]
      end

      it "does not simplify strings with @ and + characters" do
        expect([described_class.search(collection, "with@alpha"), described_class.search(collection, "with+plus")])
          .to eq([["with@alpha"], ["with+plus"]])
      end
    end

    context "when searching a Hash" do
      let(:collection) { { "foo" => "bar" } }

      it "returns a Hash" do
        expect(described_class.search(collection, "foo")).to eq "foo" => "bar"
      end

      it "preserves matching keys with nil values" do
        expect(described_class.search({ "foo" => nil }, "foo")).to eq "foo" => nil
      end
    end
  end

  describe ".search_formulae" do
    let(:fork_name) { "thirdparty/foo/testball" }

    before do
      allow($stdout).to receive(:tty?).and_return(true)

      allow(Formula).to receive_messages(full_names: ["testball", fork_name], alias_full_names: [])
      [CoreTap.instance, Tap.fetch("thirdparty/foo")].each do |tap|
        testball = formula("testball", tap:, url: "https://brew.sh/testball-1.0.tar.gz")
        allow(Formulary).to receive(:factory).with(testball.full_name).and_return(testball)
      end
      receipt = HOMEBREW_CELLAR/"testball/1.0"/AbstractTab::FILENAME
      receipt.dirname.mkpath
      receipt.write({ source: { tap: "thirdparty/foo" } }.to_json)
      write_test_file(Tap.fetch("thirdparty/foo").new_formula_path("testball"), "")
    end

    after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"thirdparty" }

    it "keeps the installed formula tap distinct in bare and qualified search results" do
      marked_fork = described_class.pretty_installed(fork_name)

      expect([described_class.search_formulae("testball"), described_class.search_formulae(fork_name)])
        .to eq([["testball", marked_fork], [marked_fork]])
    end
  end

  describe "#search_formulae" do
    let(:tab) { instance_double(Tab, installed_on_request: false) }
    let(:formula) do
      instance_double(Formula, full_name: "testball", any_version_installed?: false,
                              valid_platform?: true, deprecated?: false, disabled?: false, incompatible?: false,
                              pinned?: false, requirements: [], deps: [],
                              runtime_installed_formula_dependents: [], stable: nil, head: nil, pour_bottle?: true)
    end

    before do
      allow($stdout).to receive(:tty?).and_return(true)
      allow(Formula).to receive_messages(full_names: ["testball"], alias_full_names: [])
      allow(Formulary).to receive(:factory).with("testball").and_return(formula)
      allow(Tab).to receive(:for_formula).with(formula).and_return(tab)
    end

    it "annotates deprecated formulae" do
      allow(formula).to receive(:deprecated?).and_return(true)
      expect(described_class.search_formulae(/testball/)).to contain_exactly(include("(deprecated)"))
    end

    it "annotates disabled formulae" do
      allow(formula).to receive(:disabled?).and_return(true)
      expect(described_class.search_formulae(/testball/)).to contain_exactly(include("(disabled)"))
    end

    it "annotates incompatible formulae" do
      allow(formula).to receive(:incompatible?).and_return(true)
      expect(described_class.search_formulae(/testball/)).to contain_exactly(include("(incompatible)"))
    end

    it "does not show a red cross for disabled formulae" do
      allow(formula).to receive(:disabled?).and_return(true)
      expect(described_class.search_formulae(/testball/).join(" ")).not_to include("#{Tty.red}✘")
    end

    it "does not annotate normal formulae" do
      expect(described_class.search_formulae(/testball/)).to eq(["testball"])
    end

    it "lists a qualified formula from an untrusted tap by name" do
      allow(Formulary).to receive(:factory).with("thirdparty/foo/untrusted").and_raise(Homebrew::UntrustedTapError)

      expect(described_class.search_formulae("thirdparty/foo/untrusted")).to eq(["thirdparty/foo/untrusted"])
    end

    it "skips a qualified formula from an untrusted tap when only loadable ones are wanted" do
      allow(Formulary).to receive(:factory).with("thirdparty/foo/untrusted").and_raise(Homebrew::UntrustedTapError)

      expect(described_class.search_formulae("thirdparty/foo/untrusted", loadable_only: true)).to eq([])
    end

    it "lists a qualified formula that cannot be read by name" do
      error = FormulaUnreadableError.new("thirdparty/foo/broken", StandardError.new)
      allow(Formulary).to receive(:factory).with("thirdparty/foo/broken").and_raise(error)

      expect(described_class.search_formulae("thirdparty/foo/broken")).to eq(["thirdparty/foo/broken"])
    end

    it "lists a qualified formula whose class is missing by name" do
      error = FormulaClassUnavailableError.new("thirdparty/foo/broken", "broken.rb", "Broken", [])
      allow(Formulary).to receive(:factory).with("thirdparty/foo/broken").and_raise(error)

      expect(described_class.search_formulae("thirdparty/foo/broken")).to eq(["thirdparty/foo/broken"])
    end

    it "finds nothing for a qualified formula that does not exist" do
      error = FormulaUnavailableError.new("thirdparty/foo/missing")
      allow(Formulary).to receive(:factory).with("thirdparty/foo/missing").and_raise(error)

      expect(described_class.search_formulae("thirdparty/foo/missing")).to eq([])
    end

    it "shows only the installed icon for installed formulae" do
      allow(formula).to receive_messages(any_version_installed?: true, pinned?: true)

      expect(described_class.search_formulae(/testball/))
        .to eq([described_class.pretty_installed("testball")])
    end
  end

  describe "#search_casks" do
    let(:cask) { Cask::Cask.new("testball") }

    before do
      allow(cask).to receive_messages(deprecated?: false, disabled?: false, incompatible?: false,
                                      supports_linux?: true)
      allow($stdout).to receive(:tty?).and_return(true)
      allow(Tap).to receive(:flat_map).and_return(["testball"])
      allow(Cask::CaskLoader).to receive(:load_from_name).with("testball").and_return(cask)
    end

    it "annotates deprecated casks" do
      allow(cask).to receive(:deprecated?).and_return(true)
      expect(described_class.search_casks(/testball/)).to contain_exactly(include("(deprecated)"))
    end

    it "annotates disabled casks" do
      allow(cask).to receive(:disabled?).and_return(true)
      expect(described_class.search_casks(/testball/)).to contain_exactly(include("(disabled)"))
    end

    it "annotates incompatible casks" do
      allow(cask).to receive(:incompatible?).and_return(true)
      expect(described_class.search_casks(/testball/)).to contain_exactly(include("(incompatible)"))
    end

    it "does not show a red cross for disabled casks" do
      allow(cask).to receive(:disabled?).and_return(true)
      expect(described_class.search_casks(/testball/).join(" ")).not_to include("#{Tty.red}✘")
    end

    it "does not annotate normal casks" do
      expect(described_class.search_casks(/testball/)).to eq(["testball"])
    end

    it "lists casks from untrusted taps by name" do
      allow(Cask::CaskLoader).to receive(:load_from_name).with("testball").and_raise(Homebrew::UntrustedTapError)

      expect(described_class.search_casks(/testball/)).to eq(["testball"])
    end

    it "lists a qualified cask from an untrusted tap by name" do
      allow(Cask::CaskLoader).to receive(:load).with("foo/bar/untrusted").and_raise(Homebrew::UntrustedTapError)

      expect(described_class.search_casks("foo/bar/untrusted")).to eq(["foo/bar/untrusted"])
    end

    it "skips a qualified cask from an untrusted tap when only loadable ones are wanted" do
      allow(Cask::CaskLoader).to receive(:load).with("foo/bar/untrusted").and_raise(Homebrew::UntrustedTapError)

      expect(described_class.search_casks("foo/bar/untrusted", loadable_only: true)).to eq([])
    end

    it "lists invalid casks by name" do
      error = Cask::CaskInvalidError.new("testball")
      allow(Cask::CaskLoader).to receive(:load_from_name).with("testball").and_raise(error)

      expect(described_class.search_casks(/testball/)).to eq(["testball"])
    end

    it "lists unreadable casks by name" do
      error = Cask::CaskUnreadableError.new("testball")
      allow(Cask::CaskLoader).to receive(:load_from_name).with("testball").and_raise(error)

      expect(described_class.search_casks(/testball/)).to eq(["testball"])
    end

    it "lists a qualified invalid cask by name" do
      error = Cask::CaskInvalidError.new("invalid")
      allow(Cask::CaskLoader).to receive(:load).with("foo/bar/invalid").and_raise(error)

      expect(described_class.search_casks("foo/bar/invalid")).to eq(["foo/bar/invalid"])
    end

    it "finds nothing for a qualified cask that does not exist" do
      expect(described_class.search_casks("foo/bar/missing")).to eq([])
    end

    it "hides macOS-only casks on Linux", :needs_linux do
      allow(cask).to receive(:supports_linux?).and_return(false)

      expect(described_class.search_casks(/testball/)).to eq([])
    end

    it "shows Linux-compatible casks on Linux", :needs_linux do
      expect(described_class.search_casks(/testball/)).to eq(["testball"])
    end

    it "shows only the installed icon for installed casks" do
      allow(cask).to receive(:any_version_installed?).and_return(true)

      expect(described_class.search_casks(/testball/))
        .to eq([described_class.pretty_installed("testball")])
    end

    it "does not evaluate cask source in cask file names" do
      allow(Tap).to receive(:flat_map)
        .and_return(['cask "testball" do HOMEBREW_CACHE.join("evaluated").write("yes") end'])
      allow(Cask::CaskLoader).to receive(:load).and_call_original
      allow(Cask::CaskLoader).to receive(:load_from_name).and_call_original

      described_class.search_casks(/testball/)

      expect(HOMEBREW_CACHE/"evaluated").not_to exist
    end

    it "loads tap-qualified casks by full name" do
      allow(Tap).to receive(:flat_map).and_return(["thirdparty/foo/testball"])
      allow(Cask::CaskLoader).to receive(:load).with("thirdparty/foo/testball").and_return(cask)

      expect(described_class.search_casks(/testball/)).to eq(["testball"])
    end

    it "loads the cask loader itself" do
      script = 'require "global"; require "search"; ' \
               'print Homebrew::Search.search_casks("homebrew/cask/nonexistent-cask").inspect'
      expect(Utils.popen_read({ "HOMEBREW_NO_INSTALL_FROM_API" => "1" },
                              RUBY_PATH, "-I", HOMEBREW_LIBRARY_PATH.to_s, "-e", script, err: :out)).to eq("[]")
    end
  end

  describe "#search_casks with a token in two taps", :cask, :trust_store do
    include_context "with a cask installed from a third-party tap"

    it "marks only the matching tap as installed for bare and qualified searches" do
      allow($stdout).to receive(:tty?).and_return(true)
      allow(described_class).to receive(:ignore_cask?).and_return(false)
      marked_fork = described_class.pretty_installed(fork_name)

      expect([described_class.search_casks("pharo"), described_class.search_casks(fork_name)])
        .to eq([["pharo", marked_fork], [marked_fork]])
    end
  end

  describe ".search_names" do
    before do
      allow(Formula).to receive_messages(full_names: ["foo/bar/testball"], alias_full_names: [])
      allow(Formulary).to receive(:factory).with("foo/bar/testball").and_raise(Homebrew::UntrustedTapError)
      allow(Tap).to receive(:flat_map).and_return(["foo/bar/testball"])
      allow(Cask::CaskLoader).to receive(:load).with("foo/bar/testball").and_raise(Homebrew::UntrustedTapError)
    end

    it "leaves out packages that cannot be loaded whichever types are searched" do
      results = [[], ["--formula"], ["--cask"]].flat_map do |flags|
        args = Homebrew::Cmd::Desc.new([*flags, "min_arg_placeholder"]).args
        described_class.search_names("testball", args, loadable_only: true)
      end

      expect(results).to all(be_empty)
    end
  end

  describe "#search_descriptions" do
    let(:args) { Homebrew::Cmd::Desc.new(["min_arg_placeholder"]).args }

    shared_context "with api" do
      let(:api_formulae) do
        {
          "testball" => {
            "desc"                 => "Some test",
            "homepage"             => "https://brew.sh/testball",
            "license"              => "MIT",
            "ruby_source_checksum" => "abc123",
            "stable_url_args"      => ["https://brew.sh/testball-1.0.tar.gz", {}],
            "stable_version"       => "1.0",
          },
        }
      end

      let(:api_casks) do
        {
          "testball" => {
            "desc"    => "Some test",
            "names"   => ["Test Ball"],
            "sha256"  => "abc123",
            "url"     => "https://brew.sh/testball.zip",
            "version" => "1.0",
          },
        }
      end

      before do
        allow(Homebrew::API::Internal).to receive_messages(formula_hashes: api_formulae, cask_hashes: api_casks)
        allow(Homebrew::API::Internal).to receive(:formula_names) { api_formulae.keys }
        allow(Homebrew::API::Internal).to receive(:formula_name?) { |name| api_formulae.key?(name) }
        allow(Homebrew::API::Internal).to receive(:formula_hash) { |name| api_formulae[name] }
        allow(Homebrew::API::Internal).to receive(:cask_names) { api_casks.keys }
        allow(Homebrew::API::Internal).to receive(:cask_name?) { |token| api_casks.key?(token) }
        allow(Homebrew::API::Internal).to receive(:cask_hash) { |token| api_casks[token] }
      end
    end

    context "with api" do
      include_context "with api"

      it "searches formula descriptions" do
        expect { described_class.search_descriptions(described_class.query_regexp("some"), args) }
          .to output(/testball: Some test/).to_stdout
      end

      it "searches cask descriptions" do
        expect { described_class.search_descriptions(described_class.query_regexp("ball"), args) }
          .to output(/testball: \(Test Ball\) Some test/).to_stdout
          .and not_to_output(/testball: Some test/).to_stdout
      end

      it "searches cask names without descriptions" do
        api_casks["testball"]["desc"] = nil

        expect do
          described_class.search_descriptions(described_class.query_regexp("ball"), args, show_missing: true)
        end
          .to output(/testball: \(Test Ball\) \[no description\]/).to_stdout
      end
    end

    context "with api and trusted descriptions" do
      include_context "with api"

      let(:cache_store) { instance_double(DescriptionCacheStore) }

      before do
        allow(DescriptionCacheStore).to receive(:new).and_return(cache_store)
        allow(CacheStoreDatabase).to receive(:use).with(:descriptions).and_yield(instance_double(CacheStoreDatabase))
      end

      it "searches all trusted descriptions" do
        expect(Descriptions).to receive(:search).with("some", Descriptions::SearchField::Description, cache_store)
                                                .and_return(instance_double(Descriptions, print: nil))

        args = Homebrew::Cmd::Desc.new(["--formula", "min_arg_placeholder"]).args
        described_class.search_descriptions("some", args)
      end
    end
  end
end
