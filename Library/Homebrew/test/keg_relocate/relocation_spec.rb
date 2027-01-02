# typed: true
# frozen_string_literal: true

require "keg_relocate"

RSpec.describe Keg::Relocation do
  let(:prefix) { HOMEBREW_PREFIX.to_s }
  let(:cellar) { HOMEBREW_CELLAR.to_s }
  let(:repository) { HOMEBREW_REPOSITORY.to_s }
  let(:library) { HOMEBREW_LIBRARY.to_s }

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

    expect(relocation.replacement_pair_for(:prefix)).to eq [described_class.path_to_regex(prefix),
                                                            "@@HOMEBREW_PREFIX@@"]
    expect(relocation.replacement_pair_for(:cellar)).to eq [described_class.path_to_regex(/#{cellar}/o),
                                                            "@@HOMEBREW_CELLAR@@"]
    expect(relocation.replacement_pair_for(:repository_placeholder)).to eq ["@@HOMEBREW_REPOSITORY@@", repository]
    expect(relocation.replacement_pair_for(:library_placeholder)).to eq ["@@HOMEBREW_LIBRARY@@", library]
  end

  specify "#replace_text!", :aggregate_failures do
    relocation = setup_relocation

    text = +"foo"
    relocation.replace_text!(text)
    expect(text).to eq "foo"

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

  specify "#replace_text! handles Free Pascal search paths" do
    text = "-Fu#{cellar}/units -Fl#{prefix}/lib -FD#{prefix}/bin -Fr#{prefix}/msg -Fx#{prefix}/other"

    setup_relocation.replace_text!(text)

    expect(text).to eq "-Fu@@HOMEBREW_CELLAR@@/units -Fl@@HOMEBREW_PREFIX@@/lib " \
                       "-FD@@HOMEBREW_PREFIX@@/bin -Fr@@HOMEBREW_PREFIX@@/msg -Fx#{prefix}/other"
  end

  specify "::path_to_regex", :aggregate_failures do
    %w[-F -I -L -isystem].each do |flag|
      expect(described_class.path_to_regex(prefix)).to match("#{flag}#{prefix}")
    end
    expect(described_class.path_to_regex("foo.bar")).to match("foo.bar")
    expect(described_class.path_to_regex("foo.bar")).not_to match("fooxbar")
    expect(described_class.path_to_regex(/foo.bar/)).to match("fooxbar")
  end
end
