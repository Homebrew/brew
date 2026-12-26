# typed: true
# frozen_string_literal: true

require "keg_relocate"

RSpec.describe Keg::Relocation do
  subject(:prefix) { HOMEBREW_PREFIX.to_s }

  let(:cellar) { HOMEBREW_CELLAR.to_s }
  let(:repository) { HOMEBREW_REPOSITORY.to_s }
  let(:library) { HOMEBREW_LIBRARY.to_s }
  let(:escaped_cellar) { /(?:(?<=-F|-I|-L|-isystem)|(?<![a-zA-Z0-9]))#{HOMEBREW_CELLAR}/o }

  def escaped_prefix = /(?:(?<=-F|-I|-L|-isystem)|(?<![a-zA-Z0-9]))#{Regexp.escape(HOMEBREW_PREFIX.to_s)}/o

  def setup_relocation
    relocation = Keg::Relocation.new
    relocation.add_replacement_pair :prefix, prefix, "@@HOMEBREW_PREFIX@@", path: true
    relocation.add_replacement_pair :cellar, /#{cellar}/o, "@@HOMEBREW_CELLAR@@", path: true
    relocation.add_replacement_pair :repository_placeholder, "@@HOMEBREW_REPOSITORY@@", repository
    relocation.add_replacement_pair :library_placeholder, "@@HOMEBREW_LIBRARY@@", library
    relocation
  end

  specify "#add_replacement_pair", :aggregate_failures do
    relocation = setup_relocation

    expect(relocation.replacement_pair_for(:prefix)).to eq [escaped_prefix, "@@HOMEBREW_PREFIX@@"]
    expect(relocation.replacement_pair_for(:cellar)).to eq [escaped_cellar, "@@HOMEBREW_CELLAR@@"]
    expect(relocation.replacement_pair_for(:repository_placeholder)).to eq ["@@HOMEBREW_REPOSITORY@@", repository]
    expect(relocation.replacement_pair_for(:library_placeholder)).to eq ["@@HOMEBREW_LIBRARY@@", library]
  end

  describe "#replace_text!" do
    let(:relocation) { setup_relocation }

    it "leaves text without placeholders unchanged" do
      text = +"foo"
      relocation.replace_text!(text)
      expect(text).to eq "foo"
    end

    it "replaces the prefix and cellar placeholders" do
      text = <<~TEXT
        #{prefix}/foo
        #{cellar}/foo
        foo#{prefix}/bar
        foo#{cellar}/bar
        @@HOMEBREW_REPOSITORY@@/foo
        foo@@HOMEBREW_LIBRARY@@/bar
      TEXT
      relocation.replace_text!(text)
      expect(text).to eq <<~REPLACED
        @@HOMEBREW_PREFIX@@/foo
        @@HOMEBREW_CELLAR@@/foo
        foo#{prefix}/bar
        foo#{cellar}/bar
        #{repository}/foo
        foo#{library}/bar
      REPLACED
    end
  end

  specify "::path_to_regex", :aggregate_failures do
    expect(described_class.path_to_regex(prefix)).to eq escaped_prefix
    expect(described_class.path_to_regex("foo.bar")).to eq(/(?:(?<=-F|-I|-L|-isystem)|(?<![a-zA-Z0-9]))foo\.bar/)
    expect(described_class.path_to_regex(/#{cellar}/o)).to eq escaped_cellar
    expect(described_class.path_to_regex(/foo.bar/)).to eq(/(?:(?<=-F|-I|-L|-isystem)|(?<![a-zA-Z0-9]))foo.bar/)
  end
end
