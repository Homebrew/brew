# typed: strict
# frozen_string_literal: true

require "keg_relocate"

RSpec.describe Keg do
  sig { returns(Keg) }
  subject(:keg) { described_class.new(HOMEBREW_CELLAR/"foo/1.0.0") }

  before { (HOMEBREW_CELLAR/"foo/1.0.0").mkpath }

  sig { params(path: String).returns(Regexp) }
  def path_regex(path) = Keg::Relocation.path_to_regex(path)

  sig { returns(String) }
  def url = "https://brew.sh/foo-1.0.tar.gz"

  describe "#prepare_relocation_to_placeholders" do
    it "replaces the repository separately when it is not the prefix" do
      stub_const("HOMEBREW_REPOSITORY", Pathname("/repository"))

      expect(keg.prepare_relocation_to_placeholders.replacement_pair_for(:repository))
        .to eq [path_regex("/repository"), "@@HOMEBREW_REPOSITORY@@"]
    end

    context "when the prefix is `/usr/local`" do
      before { stub_const("HOMEBREW_PREFIX", Pathname("/usr/local")) }

      it "only replaces Homebrew's own directories when the formula is unavailable", :aggregate_failures do
        allow(Formula).to receive(:[]).with("foo").and_raise(FormulaUnavailableError.new("foo"))

        relocation = keg.prepare_relocation_to_placeholders

        expect(relocation.replacement_pair_for(:prefix))
          .to eq [path_regex("/usr/local/opt"), "@@HOMEBREW_PREFIX@@/opt"]
        expect(relocation.replacement_pair_for(:etc_name))
          .to eq [path_regex("/usr/local/etc/foo"), "@@HOMEBREW_PREFIX@@/etc/foo"]
      end

      it "only replaces Homebrew's own directories for a formula without a tap" do
        allow(Formula).to receive(:[]).with("foo").and_return(formula("foo", path: mktmpdir/"foo.rb", url:))

        expect(keg.prepare_relocation_to_placeholders.replacement_pair_for(:prefix))
          .to eq [path_regex("/usr/local/opt"), "@@HOMEBREW_PREFIX@@/opt"]
      end

      it "replaces the whole prefix for a formula whose tap disables selective relocation" do
        tap = Tap.fetch("homebrew/foo")
        allow(tap).to receive(:disabled_new_usr_local_relocation_formulae).and_return(["foo"])
        allow(Formula).to receive(:[]).with("foo").and_return(formula("foo", tap:, url:))

        expect(keg.prepare_relocation_to_placeholders.replacement_pair_for(:prefix))
          .to eq [path_regex("/usr/local"), "@@HOMEBREW_PREFIX@@"]
      end
    end
  end

  describe "#prepare_relocation_to_locations" do
    it "points Java at the keg's OpenJDK dependency" do
      tab = Tab.empty
      tab.tabfile = keg/AbstractTab::FILENAME
      tab.runtime_dependencies = %w[openssl@3 openjdk@17].map { |name| { "full_name" => name, "version" => "1.0" } }
      tab.write

      expect(keg.prepare_relocation_to_locations.replacement_pair_for(:java))
        .to match ["@@HOMEBREW_JAVA@@", start_with("#{HOMEBREW_PREFIX}/opt/openjdk@17/libexec")]
    end
  end
end
