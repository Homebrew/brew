# typed: true
# frozen_string_literal: true

require "keg_relocate"
require "stringio"

RSpec.describe Keg do
  subject(:keg) { described_class.new(HOMEBREW_CELLAR/"foo/1.0.0") }

  sig { returns(Pathname) }
  let(:dir) { HOMEBREW_CELLAR/"foo/1.0.0" }
  sig { returns(Pathname) }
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

  specify "::text_matches_in_file finds assigned vendor directories before installation", :aggregate_failures do
    completions = HOMEBREW_PREFIX/"share/fish/vendor_completions.d"
    assignment = "set __extra_completionsdir #{completions}"
    file.binwrite("\0#{assignment}\0#{completions}\0set missing #{completions}/missing\0")
    expect(completions).not_to exist

    result = described_class.text_matches_in_file(file, HOMEBREW_PREFIX.to_s, [], [], ["foo"])
    expect(result).to eq [[assignment, "1"]]
  end

  specify "::text_matches_in_file finds a prefix assigned with an equals sign" do
    assignment = "qt_prfxpath=#{dir}"
    sibling = Pathname("#{dir}-other")
    sibling.mkpath
    file.binwrite("\0#{assignment}\0other=#{sibling}\0linked=#{file}\0")

    expect(described_class.text_matches_in_file(file, dir.to_s, [], [file.to_s], nil)).to eq [[assignment, "1"]]
  end

  test_each(%w[luajit-2.1/?.lua lua/5.5/?/init.lua lua/5.5/?.so]) do |template|
    specify "::text_matches_in_file finds Lua module directories for #{template}" do
      search_path = "./?.lua;#{dir}/share/#{template};/usr/share/lua/?.lua"
      (dir/"share").mkpath
      file.binwrite("\0#{search_path}\0#{dir}/missing/#{template}\0")

      expect(described_class.text_matches_in_file(file, dir.to_s, [], [], ["foo"])).to eq [[search_path, "1"]]
    end
  end

  test_each(["file://#{HOMEBREW_PREFIX}/etc/xml/catalog", "#{HOMEBREW_PREFIX}/etc/sgml/catalog"]) do |catalogue|
    specify "::text_matches_in_file finds the default catalogue at #{catalogue} before installation" do
      file.binwrite("\0#{catalogue}\0#{catalogue}.bak\0See #{catalogue}\0")

      result = described_class.text_matches_in_file(file, HOMEBREW_PREFIX.to_s, [], [], ["foo"])
      expect(result).to eq [[catalogue, "1"]]
    end
  end

  test_each(%w[var/locate/locatedb var/run/pcscd.comm]) do |path|
    specify "::text_matches_in_file finds #{path} before it is created at runtime" do
      runtime_path = HOMEBREW_PREFIX/path
      file.binwrite("\0#{runtime_path}\0See #{runtime_path}\0#{runtime_path} is missing\0")

      result = described_class.text_matches_in_file(file, HOMEBREW_PREFIX.to_s, [], [], ["foo"])
      expect(result).to eq [[runtime_path.to_s, "1"]]
    end
  end

  specify "::text_matches_in_file finds optional terminfo directories before ncurses is installed" do
    terminfo = HOMEBREW_PREFIX/"opt/ncurses/share/terminfo"
    search_path = "#{terminfo}:/usr/share/terminfo"
    file.binwrite("\0#{search_path}\0#{terminfo}.bak\0See #{terminfo}\0")

    result = described_class.text_matches_in_file(file, HOMEBREW_PREFIX.to_s, [], [], ["foo"])
    expect(result).to eq [[search_path, "1"]]
  end

  specify "::text_matches_in_file finds terminfo even when ncurses is not a runtime dependency" do
    ncurses = HOMEBREW_CELLAR/"ncurses/1.0"
    (ncurses/"share/terminfo").mkpath
    (HOMEBREW_PREFIX/"opt").install_symlink ncurses => "ncurses"
    search_path = "/usr/share/terminfo:#{HOMEBREW_PREFIX}/opt/ncurses/share/terminfo"
    file.binwrite("\0#{search_path}\0")

    result = described_class.text_matches_in_file(file, HOMEBREW_PREFIX.to_s, [], [], ["foo"])
    expect(result).to eq [[search_path, "1"]]
  end

  specify "::text_matches_in_file finds library directories in CLISP's marked assignments" do
    assignment = "%MAGIC%LISPLIBDIR=#{dir}"
    file.binwrite("\0#{assignment}\0%OTHER%LISPLIBDIR=#{dir}\0See #{assignment}\0")

    expect(described_class.text_matches_in_file(file, dir.to_s, [], [], ["foo"])).to eq [[assignment, "1"]]
  end

  specify "::text_matches_in_file finds a path containing non-ASCII characters" do
    ENV["LC_ALL"] = "en_US.UTF-8"
    (dir/"José").mkpath
    file.binwrite("\0#{dir}/José\0".b)
    if ENV["HOMEBREW_TEST_GENERIC_OS"] && OS.kernel_name == "Linux"
      # Generic mode does not load the Linux encoding flags for GNU strings.
      allow(described_class).to receive(:strings_encoding_args).and_return(["-e", "S"])
    end

    expect(described_class.text_matches_in_file(file, dir.to_s, [], [], nil).count).to eq 1
  end

  specify "::text_matches_in_file reports paths outside the Cellar when filtering by dependency", :every_os do
    outside = mktmpdir/"outside.txt"
    FileUtils.touch outside
    file.binwrite("\0#{outside}\0")

    expect(described_class.text_matches_in_file(file, outside.dirname.to_s, [], [], ["foo"]))
      .to eq [[outside.to_s, "1"]]
  end

  specify "::each_candidate_string still yields runs that are not valid UTF-8" do
    setup_file

    # `strings -` uses locale-dependent `isprint()`, so a run can include invalid
    # UTF-8. Detection must not drop it, or the build prefix could go undetected.
    fake_output = "2a53 \xFF\xFE#{dir}/bad\n1000 #{dir}/file.txt\n".b
    allow(Utils).to receive(:popen_read).and_yield(StringIO.new(fake_output))

    candidates = []
    described_class.each_candidate_string(file, dir.to_s) { |candidate| candidates << candidate }

    expect(candidates).to eq [["2a53", "\xFF\xFE#{dir}/bad".b], ["1000", "#{dir}/file.txt"]]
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

    specify "ignores recorded paths that escape the keg through a symlinked parent" do
      outside = dir.parent/"outside"
      outside.mkpath
      victim = outside/"victim.txt"
      victim.atomic_write "#{placeholder}/file.txt\n"
      FileUtils.ln_s outside, dir/"linked"

      changed = keg.replace_text_in_files(setup_relocation(placeholders: true),
                                          files: [Pathname("linked/victim.txt")])

      expect([victim.read, changed]).to match(["#{placeholder}/file.txt\n", be_empty])
    end

    specify "ignores recorded paths that do not exist" do
      expect { keg.replace_text_in_files(setup_relocation, files: [Pathname("missing.txt")]) }
        .not_to raise_error
    end

    specify "rewrites a file in place when its directory is not writable" do
      setup_file placeholders: true
      dir.chmod 0555

      keg.replace_text_in_files(setup_relocation(placeholders: true), files: [file])

      expect(file.read).to start_with "#{dir}/file.txt\n"
    ensure
      dir.chmod 0755
    end

    specify "replaces the whole prefix in Homebrew-created files when bottling with selective relocation",
            :aggregate_failures do
      stub_const("HOMEBREW_PREFIX", Pathname("/usr/local"))
      allow(Formula).to receive(:[]).with("foo").and_raise(FormulaUnavailableError.new("foo"))
      service = dir/"homebrew.foo.service"
      [file, service].each { |text_file| text_file.atomic_write "/usr/local/bin/foo\n" }

      keg.replace_text_in_files(keg.prepare_relocation_to_placeholders, files: [file, service], bottling: true)

      expect(file.read).to eq "/usr/local/bin/foo\n"
      expect(service.read).to eq "@@HOMEBREW_PREFIX@@/bin/foo\n"
    end

    specify "replaces placeholders in Homebrew-created files when pouring into /usr/local" do
      stub_const("HOMEBREW_PREFIX", Pathname("/usr/local"))
      allow(Formula).to receive(:[]).with("foo").and_raise(FormulaUnavailableError.new("foo"))
      files = [file, dir/"homebrew.foo.service", dir/"homebrew.mxcl.foo.plist", dir/"sh.brew.foo.timer"]
      files.each { |text_file| text_file.atomic_write "@@HOMEBREW_PREFIX@@/bin/foo\n/usr/local/share/foo\n" }

      keg.replace_text_in_files(keg.prepare_relocation_to_locations, files:)

      expect(files.map(&:read)).to all(eq("/usr/local/bin/foo\n/usr/local/share/foo\n"))
    end
  end

  specify "#replace_locations_with_placeholders returns its file lists" do
    linkage_files = [Pathname("bin/foo")]
    changed_files = [Pathname("share/foo")]
    allow(keg).to receive_messages(relocate_dynamic_linkage: linkage_files, replace_text_in_files: changed_files)

    expect(keg.replace_locations_with_placeholders).to eq([changed_files, linkage_files])
  end

  context "with a signed PHP archive" do
    let(:stub) { "#!/usr/bin/env php\n<?php __HALT_COMPILER(); ?>\n" }
    let(:trailer) { "\x04\0\0\0GBMB" }

    it "preserves the signed bytes when bottling an executable without an extension", :every_os do
      archive = dir/"composer"
      contents = "#{stub}\0'#{HOMEBREW_PREFIX}/etc/openssl/cert.pem'\0#{trailer}"
      archive.binwrite(contents)

      keg.replace_locations_with_placeholders

      expect(archive.binread).to eq contents
    end

    it "restores placeholders recorded in older bottles" do
      file.binwrite("#{stub}\0@@HOMEBREW_PREFIX@@/etc/cert.pem\0#{trailer}")

      keg.replace_placeholders_with_locations([file.basename], skip_linkage: true)

      expect(file.binread).to eq "#{stub}\0#{HOMEBREW_PREFIX}/etc/cert.pem\0#{trailer}"
    end

    it "does not patch a signed archive without a shebang as a raw binary" do
      contents = "<?php __HALT_COMPILER(); ?>\0#{dir}/lib\0#{trailer}"
      file.binwrite(contents)

      keg.relocate_build_prefix(keg, dir, dir.parent)

      expect(file.binread).to eq contents
    end
  end
end
