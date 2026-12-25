# typed: true
# frozen_string_literal: true

require "keg_relocate"
require "stringio"

RSpec.describe Keg do
  subject(:keg) { described_class.new(HOMEBREW_CELLAR/"foo/1.0.0") }

  let(:dir) { HOMEBREW_CELLAR/"foo/1.0.0" }
  let(:file) { dir/"file.txt" }
  let(:placeholder) { "@@PLACEHOLDER@@" }

  before do
    dir.mkpath
  end

  def setup_file(placeholders: false)
    path = placeholders ? placeholder : dir
    file.atomic_write <<~EOS
      #{path}/file.txt
      /foo#{path}/file.txt
      foo/bar:#{path}/file.txt
      foo/bar:/foo#{path}/file.txt
      #{path}/bar.txt:#{path}/baz.txt
    EOS
  end

  def setup_relocation(placeholders: false)
    relocation = Keg::Relocation.new

    if placeholders
      relocation.add_replacement_pair :dir, placeholder, dir.to_s
    else
      relocation.add_replacement_pair :dir, dir.to_s, placeholder, path: true
    end

    relocation
  end

  specify "::text_matches_in_file", :aggregate_failures do
    setup_file

    result = described_class.text_matches_in_file(file, placeholder, [], [], nil)
    expect(result.count).to eq 0

    result = described_class.text_matches_in_file(file, dir.to_s, [], [], nil)
    expect(result.count).to eq 2
  end

  specify "::text_matches_in_file finds a path preceded by a non-ASCII byte" do
    ENV["LC_ALL"] = "en_US.UTF-8"
    file.binwrite("\0\xD6#{dir}/file.txt\0".b)

    expect(described_class.text_matches_in_file(file, dir.to_s, [], [], nil).count).to eq 1
  end

  specify "::text_matches_in_file finds paths set in embedded shell code" do
    assignment = "set __extra_functionsdir #{file}"
    file.binwrite("\0#{assignment}\nset missing #{dir}/missing\nSee #{file}\0")

    expect(described_class.text_matches_in_file(file, dir.to_s, [], [], nil)).to eq [[assignment, "1"]]
  end

  specify "::text_matches_in_file finds a prefix assigned with an equals sign" do
    assignment = "qt_prfxpath=#{dir}"
    sibling = Pathname("#{dir}-other")
    sibling.mkpath
    file.binwrite("\0#{assignment}\0other=#{sibling}\0linked=#{file}\0")

    expect(described_class.text_matches_in_file(file, dir.to_s, [], [file.to_s], nil)).to eq [[assignment, "1"]]
  end

  describe ".text_matches_in_file" do
    before do
      ENV["LC_ALL"] = "en_US.UTF-8"
      (dir/"José").mkpath
      file.binwrite("\0#{dir}/José\0".b)
      if ENV["HOMEBREW_TEST_GENERIC_OS"] && OS.kernel_name == "Linux"
        # Generic mode does not load the Linux encoding flags for GNU strings.
        allow(described_class).to receive(:strings_encoding_args).and_return(["-e", "S"])
      end
    end

    specify "::text_matches_in_file finds a path containing non-ASCII characters" do
      expect(described_class.text_matches_in_file(file, dir.to_s, [], [], nil).count).to eq 1
    end
  end

  describe ".each_candidate_string" do
    before do
      setup_file

      # `strings -` uses locale-dependent `isprint()`, so a run can include invalid
      # UTF-8. Detection must not drop it, or the build prefix could go undetected.
      fake_output = "2a53 \xFF\xFE#{dir}/bad\n1000 #{dir}/file.txt\n".b
      allow(Utils).to receive(:popen_read).and_yield(StringIO.new(fake_output))
    end

    specify "::each_candidate_string still yields runs that are not valid UTF-8" do
      candidates = []
      described_class.each_candidate_string(file, dir.to_s) { |candidate| candidates << candidate }

      expect(candidates).to eq [["2a53", "\xFF\xFE#{dir}/bad".b], ["1000", "#{dir}/file.txt"]]
    end
  end

  describe "#replace_text_in_files" do
    specify "with paths" do
      setup_file
      relocation = setup_relocation

      keg.replace_text_in_files(relocation, files: [file])
      contents = File.read file

      expect(contents).to eq <<~EOS
        #{placeholder}/file.txt
        /foo#{dir}/file.txt
        foo/bar:#{placeholder}/file.txt
        foo/bar:/foo#{dir}/file.txt
        #{placeholder}/bar.txt:#{placeholder}/baz.txt
      EOS
    end

    specify "with placeholders" do
      setup_file placeholders: true
      relocation = setup_relocation placeholders: true

      keg.replace_text_in_files(relocation, files: [file])
      contents = File.read file

      expect(contents).to eq <<~EOS
        #{dir}/file.txt
        /foo#{dir}/file.txt
        foo/bar:#{dir}/file.txt
        foo/bar:/foo#{dir}/file.txt
        #{dir}/bar.txt:#{dir}/baz.txt
      EOS
    end

    specify "ignores recorded paths that escape the keg" do
      outside = dir.parent/"escape.txt"
      outside.atomic_write "#{placeholder}/file.txt\n"

      changed = keg.replace_text_in_files(setup_relocation(placeholders: true),
                                          files: [Pathname("../escape.txt"), outside])

      expect([outside.read, changed]).to match(["#{placeholder}/file.txt\n", be_empty])
    end

    context "with a symlinked parent" do
      let(:outside) { dir.parent/"outside" }

      let(:victim) { outside/"victim.txt" }

      before do
        outside.mkpath

        victim.atomic_write "#{placeholder}/file.txt\n"
        FileUtils.ln_s outside, dir/"linked"
      end

      specify "ignores recorded paths that escape the keg" do
        changed = keg.replace_text_in_files(setup_relocation(placeholders: true),
                                            files: [Pathname("linked/victim.txt")])

        expect([victim.read, changed]).to match(["#{placeholder}/file.txt\n", be_empty])
      end
    end

    specify "ignores recorded paths that do not exist" do
      expect { keg.replace_text_in_files(setup_relocation, files: [Pathname("missing.txt")]) }
        .not_to raise_error
    end
  end

  specify "#replace_locations_with_placeholders returns its file lists" do
    linkage_files = [Pathname("bin/foo")]
    changed_files = [Pathname("share/foo")]
    allow(keg).to receive_messages(relocate_dynamic_linkage: linkage_files, replace_text_in_files: changed_files)

    expect(keg.replace_locations_with_placeholders).to eq([changed_files, linkage_files])
  end
end
