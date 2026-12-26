# typed: true
# frozen_string_literal: true

require "keg"
require "stringio"

RSpec.describe Keg do
  def dst = HOMEBREW_PREFIX/"bin"/"helloworld"
  def nonexistent = Pathname.new("/some/nonexistent/path")
  let!(:keg) { setup_test_keg("foo", "1.0") }
  let(:kegs) { [] }

  include FileUtils

  def setup_test_keg(name, version, suffix: nil)
    path = HOMEBREW_CELLAR/name/version
    (path/"bin").mkpath

    %w[hiworld helloworld goodbye_cruel_world].each do |file|
      touch path/"bin"/"#{file}#{suffix}"
    end

    keg = Keg.new(path)
    kegs << keg
    keg
  end

  before do
    (HOMEBREW_PREFIX/"bin").mkpath
    (HOMEBREW_PREFIX/"lib").mkpath
  end

  after do
    kegs.each(&:unlink)
    rmtree HOMEBREW_PREFIX/"lib"
  end

  specify "::all" do
    expect(described_class.all).to eq([keg])
  end

  describe "#deleted_formula?" do
    it "returns true when no tap provides the formula" do
      expect(keg.deleted_formula?).to be true
    end

    it "returns false when a tap provides the formula" do
      formula_path = CoreTap.instance.new_formula_path("foo")
      formula_path.dirname.mkpath
      formula_path.write ""

      expect(keg.deleted_formula?).to be false
    end
  end

  describe "#formula_preserve_rpath?" do
    let(:fallback_formula) do
      formula("foo", url: "foo-1.0")
    end

    before { stub_formula_loader(fallback_formula, "foo", call_original: true) }

    test_each([true, false]) do |preserve_rpath|
      it "uses preserve_rpath=#{preserve_rpath} from the installed formula" do
        allow(fallback_formula).to receive(:preserve_rpath?).and_return(!preserve_rpath)
        (keg/".brew").mkpath
        (keg/".brew/foo.rb").write <<~RUBY
          class Foo < Formula
            url "foo-1.0"
            preserve_rpath value: #{preserve_rpath}
          end
        RUBY

        expect(keg.formula_preserve_rpath?).to be(preserve_rpath)
      end
    end

    it "falls back to the current formula when the installed formula is missing" do
      allow(fallback_formula).to receive(:preserve_rpath?).and_return(true)

      expect(keg.formula_preserve_rpath?).to be(true)
    end

    it "returns false when neither formula is available" do
      allow(Formulary).to receive(:factory).with("foo").and_raise(FormulaUnavailableError.new("foo"))

      expect(keg.formula_preserve_rpath?).to be(false)
    end
  end

  it "checks existing Python site-packages directories without running Python" do
    site_packages = HOMEBREW_PREFIX/"lib/python3.14/site-packages"
    site_packages.mkpath
    allow(Language::Python).to receive(:major_minor_version).and_raise("must not run Python")

    expect(Class.new(described_class).must_be_writable_directories).to include(site_packages)
  end

  it "does not require a missing libexec directory" do
    stub_const("HOMEBREW_PREFIX", mktmpdir)
    keg_class = Class.new(described_class)
    expect(keg_class.must_exist_directories | keg_class.must_be_writable_directories)
      .not_to include(HOMEBREW_PREFIX/"libexec")
  end

  describe "#empty_installation?" do
    before { %w[.DS_Store INSTALL_RECEIPT.json LICENSE.txt].each { |file| touch keg/file } }

    it "recognises a populated keg", :aggregate_failures do
      expect(keg).to exist
      expect(keg).to be_a_directory
      expect(keg).not_to be_an_empty_installation
    end

    it "ignores metadata until a binary is added", :aggregate_failures do
      FileUtils.rm_r(keg/"bin")
      expect(keg).to be_an_empty_installation

      (keg/"bin").mkpath
      touch keg.join("bin", "todo")
      expect(keg).not_to be_an_empty_installation
    end
  end

  specify "#oldname_opt_records", :aggregate_failures do
    expect(keg.oldname_opt_records).to be_empty
    oldname_opt_record = HOMEBREW_PREFIX/"opt/oldfoo"
    oldname_opt_record.make_relative_symlink(HOMEBREW_CELLAR/"foo/1.0")
    expect(keg.oldname_opt_records).to eq([oldname_opt_record])
  end

  describe "#remove_oldname_opt_records" do
    let(:oldname_opt_record) { HOMEBREW_PREFIX/"opt/oldfoo" }

    before { setup_test_keg("foo", "2.0") }

    it "does not modify an opt record for a different keg" do
      oldname_opt_record.make_relative_symlink(HOMEBREW_CELLAR/"foo/2.0")
      keg.remove_oldname_opt_records
      expect(oldname_opt_record).to be_a_symlink
    end

    it "removes an opt record for the specified keg" do
      oldname_opt_record.make_relative_symlink(HOMEBREW_CELLAR/"foo/1.0")
      keg.remove_oldname_opt_records
      expect(oldname_opt_record).not_to be_a_symlink
    end

    context "with multiple opt records" do
      let!(:related_records) do
        [
          oldname_opt_record,
          HOMEBREW_PREFIX/"opt/oldfoo@1",
          HOMEBREW_PREFIX/"opt/related",
        ]
      end

      let!(:unrelated_records) do
        [
          HOMEBREW_PREFIX/"opt/oldfoo2",
          HOMEBREW_PREFIX/"opt/oldfoo@2",
          HOMEBREW_PREFIX/"opt/unrelated",
        ]
      end

      before do
        related_records.each { |record| record.make_relative_symlink(HOMEBREW_CELLAR/"foo/1.0") }
        unrelated_records.each { |record| record.make_relative_symlink(HOMEBREW_CELLAR/"foo/2.0") }
        allow(keg).to receive(:oldname_opt_records).and_return(unrelated_records + related_records)

        keg.remove_oldname_opt_records
      end

      it "handles each record", :aggregate_failures do
        expect(related_records).not_to include(be_a_symlink)
        expect(unrelated_records).to all be_a_symlink
      end
    end
  end

  describe "#link" do
    it "links a Keg", :aggregate_failures do
      expect(keg.link).to eq(3)
      (HOMEBREW_PREFIX/"bin").children.each do |c|
        expect(c.readlink).to be_relative
      end
    end

    it "fails when already linked without unlinking", :aggregate_failures do
      keg.link

      expect { keg.link }.to raise_error(Keg::AlreadyLinkedError)
      expect(keg).to be_linked
    end

    it "fails when files exist" do
      touch dst

      expect { keg.link }.to raise_error(Keg::ConflictError)
    end

    it "ignores broken symlinks at target" do
      src = keg/"bin"/"helloworld"
      dst.make_symlink(nonexistent)
      keg.link
      expect(dst.readlink).to eq(src.relative_path_from(dst.dirname))
    end

    it "also creates an opt link", :aggregate_failures do
      expect(keg).not_to be_optlinked
      keg.link
      expect(keg).to be_optlinked
    end

    specify "pkgconfig directory is created" do
      link = HOMEBREW_PREFIX/"lib"/"pkgconfig"
      (keg/"lib"/"pkgconfig").mkpath
      keg.link
      expect(link.lstat).to be_a_directory
    end

    specify "cmake directory is created" do
      link = HOMEBREW_PREFIX/"lib"/"cmake"
      (keg/"lib"/"cmake").mkpath
      keg.link
      expect(link.lstat).to be_a_directory
    end

    specify "lib/cps directory is created" do
      link = HOMEBREW_PREFIX/"lib"/"cps"
      (keg/"lib"/"cps").mkpath
      keg.link
      expect(link.lstat).to be_a_directory
    end

    specify "share/cps directory is created" do
      link = HOMEBREW_PREFIX/"share"/"cps"
      (keg/"share"/"cps").mkpath
      keg.link
      expect(link.lstat).to be_a_directory
    end

    specify "share/pwsh directory is created" do
      link = HOMEBREW_PREFIX/"share"/"pwsh"
      (keg/"share"/"pwsh"/"completions").mkpath
      FileUtils.touch keg/"share"/"pwsh"/"completions"/"_test.ps1"
      keg.link
      expect(link.lstat).to be_a_directory
    end

    context "with a symlinked Homebrew prefix" do
      around do |example|
        physical_prefix = HOMEBREW_PREFIX.parent/"physical-prefix"
        prefix_moved = false
        HOMEBREW_PREFIX.rename physical_prefix.to_s
        prefix_moved = true
        HOMEBREW_PREFIX.make_symlink physical_prefix
        example.run
      ensure
        if prefix_moved
          HOMEBREW_PREFIX.unlink if HOMEBREW_PREFIX.symlink?
          physical_prefix.rename HOMEBREW_PREFIX.to_s
        end
      end

      before do
        other_keg = setup_test_keg("bar", "1.0")
        FileUtils.rm_r other_keg/"bin"
        header = other_keg/"include/aws/s3/header.h"
        header.dirname.mkpath
        touch header
        (keg/"include/aws/auth").mkpath
        other_keg.link
        keg.link
      end

      it "merges directories when the prefix is a symlink" do
        expect(HOMEBREW_PREFIX/"include/aws/s3/header.h").to exist
      end
    end

    specify "symlinks are linked directly" do
      link = HOMEBREW_PREFIX/"lib"/"pkgconfig"

      (keg/"lib"/"example").mkpath
      (keg/"lib"/"pkgconfig").make_symlink "example"
      keg.link

      expect([Utils::Path.resolved_path(link), link.lstat]).to all(be_a_symlink)
    end

    context "when keg symlinks to another keg" do
      let(:other_keg) { setup_test_keg("bar", "1.0", suffix: "-bar") }
      let(:filename) { "libtest.dylib" }
      let(:file) { other_keg/"lib"/filename }

      before do
        file.dirname.mkpath
        touch file
        other_keg.link
      end

      it "ignores symlinks that have same relative path" do
        (keg/"lib"/filename).make_relative_symlink other_keg.opt_record/"lib"/filename
        keg.link
        expect(Utils::Path.resolved_path(HOMEBREW_PREFIX/"lib"/filename)).to eq file
      end

      it "links symlinks that have different relative path" do
        filename2 = "libtest2.dylib"
        (keg/"lib"/filename2).make_relative_symlink other_keg.opt_record/"lib"/filename
        keg.link
        expect(Utils::Path.resolved_path(HOMEBREW_PREFIX/"lib"/filename2)).to eq keg/"lib"/filename2
      end

      it "fails linking symlinks that use Cellar path" do
        (keg/"lib"/filename).make_relative_symlink other_keg/"lib"/filename
        expect { keg.link }.to raise_error(Keg::ConflictError)
      end
    end
  end

  describe "#link with dry run set to true" do
    let(:options) { { dry_run: true } }

    it "only prints what would be done", :aggregate_failures do
      expect do
        expect(keg.link(**options)).to eq(0)
      end.to output(<<~EOF).to_stdout
        #{HOMEBREW_PREFIX}/bin/goodbye_cruel_world
        #{HOMEBREW_PREFIX}/bin/helloworld
        #{HOMEBREW_PREFIX}/bin/hiworld
      EOF

      expect(keg).not_to be_linked
    end

    it "does not create directories" do
      (keg/"lib/pkgconfig").mkpath
      touch keg/"lib/pkgconfig/foo.pc"
      keg.link(**options)
      expect(HOMEBREW_PREFIX/"lib/pkgconfig").not_to exist
    end

    it "does not register info files" do
      (keg/"share/info").mkpath
      touch keg/"share/info/foo.info"
      expect(Utils::Path).not_to receive(:install_info)
      keg.link(**options)
    end

    context "with a directory shared by another keg" do
      before do
        other_keg = setup_test_keg("bar", "1.0", suffix: "-bar")
        (other_keg/"share/shared").mkpath
        touch other_keg/"share/shared/bar.txt"
        other_keg.link
      end

      it "does not relink the other keg" do
        (keg/"share/shared").mkpath
        touch keg/"share/shared/foo.txt"

        expect { keg.link(**options) }.to output(<<~EOF).to_stdout
          #{HOMEBREW_PREFIX}/bin/goodbye_cruel_world
          #{HOMEBREW_PREFIX}/bin/helloworld
          #{HOMEBREW_PREFIX}/bin/hiworld
          #{HOMEBREW_PREFIX}/share/shared/foo.txt
        EOF
      end
    end
  end

  describe "#link when a cask's binary artifact targets a file" do
    let(:cask_binary) { HOMEBREW_PREFIX/"lib/helloworld" }

    before do
      touch cask_binary
      source = cask_binary
      allow(Cask::Caskroom).to receive(:casks).and_return([Cask::Cask.new("dotnet-sdk") { binary source }])
    end

    it "overwrites the cask's symlink with a trailing warning", :aggregate_failures do
      dst.make_symlink(cask_binary)

      expect { keg.link }.to output(<<~EOS).to_stderr
        Warning: Overwrote symlinks from the dotnet-sdk cask:
          #{dst}
        To restore them, run:
          brew unlink --formula foo && brew link --cask dotnet-sdk
      EOS
      expect(dst.readlink).to eq((keg/"bin/helloworld").relative_path_from(dst.dirname))
    end

    it "warns about the cask's symlink when overwriting and forgets it afterwards", :aggregate_failures do
      dst.make_symlink(cask_binary)

      expect { keg.link(overwrite: true) }.to output(/Overwrote symlinks from the dotnet-sdk cask/).to_stderr
      keg.unlink
      expect { keg.link }.not_to output.to_stderr
    end

    context "when a later file conflicts" do
      let(:completion) { HOMEBREW_PREFIX/"share/fish/vendor_completions.d/helloworld.fish" }

      before do
        (keg/"share/fish/vendor_completions.d").mkpath
        touch keg/"share/fish/vendor_completions.d/helloworld.fish"
        touch keg/"share/zzz"
        completion.dirname.mkpath
        completion.make_symlink(cask_binary)
        touch HOMEBREW_PREFIX/"share/zzz"
        source = cask_binary
        target = completion
        allow(Cask::Caskroom).to receive(:casks)
          .and_return([Cask::Cask.new("dotnet-sdk") { binary source, target: }])
      end

      it "restores the cask's symlink in a pruned directory", :aggregate_failures do
        expect { keg.link }.to raise_error(Keg::ConflictError)
        expect(completion.readlink).to eq(cask_binary)
        expect { keg.link(dry_run: true, overwrite: true) }.not_to output.to_stderr
      end
    end

    context "when linking fails with any error" do
      before do
        dst.make_symlink(cask_binary)
        (keg/"share/info").mkpath
        touch keg/"share/info/helloworld.info"
      end

      it "restores the cask's symlink", :aggregate_failures do
        allow(Utils::Path).to receive(:install_info).and_raise("boom")

        expect { keg.link }.to raise_error(RuntimeError, "boom")
        expect(dst.readlink).to eq(cask_binary)
      end
    end

    it "does not overwrite a symlink that doesn't resolve to the cask's binary" do
      touch HOMEBREW_PREFIX/"lib/other"
      dst.make_symlink(HOMEBREW_PREFIX/"lib/other")

      expect { keg.link }.to raise_error(Keg::ConflictError)
    end
  end

  describe "#link with overwrite set to true" do
    let(:options) { { overwrite: true } }

    it "overwrite existing files" do
      touch dst
      expect([keg.link(**options), keg]).to match([3, be_linked])
    end

    it "overwrites broken symlinks" do
      dst.make_symlink "nowhere"
      expect([keg.link(**options), keg]).to match([3, be_linked])
    end

    context "with a dry run" do
      before do
        touch dst

        options[:dry_run] = true
      end

      it "supports dryrun", :aggregate_failures do
        expect do
          expect(keg.link(**options)).to eq(0)
        end.to output(<<~EOF).to_stdout
          #{dst}
        EOF

        expect(keg).not_to be_linked
      end
    end
  end

  describe "#unlink" do
    it "unlinks a Keg", :aggregate_failures do
      keg.link
      expect(dst).to be_a_symlink
      expect(keg.unlink).to eq(3)
      expect(dst).not_to be_a_symlink
    end

    it "prints linked paths during a dry run", :aggregate_failures do
      keg.link

      expect do
        keg.unlink(dry_run: true)
      end.to output(<<~EOS).to_stdout
        #{HOMEBREW_PREFIX}/bin/goodbye_cruel_world
        #{HOMEBREW_PREFIX}/bin/helloworld
        #{HOMEBREW_PREFIX}/bin/hiworld
      EOS

      expect(dst).to be_a_symlink
    end

    context "for a dry run" do
      let(:link) { HOMEBREW_PREFIX/"bin/linked_dir" }

      before do
        src = keg/"bin/linked_dir"
        src.mkpath

        link.make_relative_symlink(src)
      end

      it "prunes symlinked directories", :aggregate_failures do
        expect(Find).to receive(:prune).at_least(:once).and_call_original
        expect do
          keg.unlink(dry_run: true)
        end.to output("#{link}\n").to_stdout

        expect(link).to be_a_symlink
      end
    end

    it "prunes empty top-level directories" do
      mkpath HOMEBREW_PREFIX/"lib/foo/bar"
      mkpath keg/"lib/foo/bar"
      touch keg/"lib/foo/bar/file1"

      keg.unlink

      expect(HOMEBREW_PREFIX/"lib/foo").not_to be_a_directory
    end

    context "when pruning empty directories" do
      before do
        mkpath HOMEBREW_PREFIX/"lib/foo/bar"
        touch HOMEBREW_PREFIX/"lib/foo/.DS_Store"
        mkpath keg/"lib/foo/bar"
        touch keg/"lib/foo/bar/file1"

        keg.unlink
      end

      it "ignores .DS_Store", :aggregate_failures do
        expect(HOMEBREW_PREFIX/"lib/foo").not_to be_a_directory
        expect(HOMEBREW_PREFIX/"lib/foo/.DS_Store").not_to exist
      end
    end

    it "doesn't remove opt link" do
      keg.link
      keg.unlink
      expect(keg).to be_optlinked
    end

    it "preverves broken symlinks pointing outside the Keg" do
      keg.link
      dst.delete
      dst.make_symlink(nonexistent)
      keg.unlink
      expect(dst).to be_a_symlink
    end

    it "preverves broken symlinks pointing into the Keg" do
      keg.link
      Utils::Path.resolved_path(dst).delete
      keg.unlink
      expect(dst).to be_a_symlink
    end

    it "preverves symlinks pointing outside the Keg" do
      keg.link
      dst.delete
      dst.make_symlink(Pathname.new("/bin/sh"))
      keg.unlink
      expect(dst).to be_a_symlink
    end

    it "preserves real files" do
      keg.link
      dst.delete
      touch dst
      keg.unlink
      expect(dst).to be_a_file
    end

    it "ignores nonexistent file" do
      keg.link
      dst.delete
      expect(keg.unlink).to eq(2)
    end

    context "with conflicting links to symlinks" do
      let(:conflicting_keg) do
        a = HOMEBREW_CELLAR/"a"/"1.0"
        b = HOMEBREW_CELLAR/"b"/"1.0"

        (a/"lib"/"example").mkpath
        (a/"lib"/"example2").make_symlink "example"
        (b/"lib"/"example2").mkpath

        a = described_class.new(a)
        b = described_class.new(b)
        a.link
        b
      end

      let(:lib) { HOMEBREW_PREFIX/"lib" }

      it "leaves existing links in place", :aggregate_failures do
        conflicting_keg
        expect(lib.children.length).to eq(2)
        expect { conflicting_keg.link }.to raise_error(Keg::ConflictError)
        expect(lib.children.length).to eq(2)
      end
    end

    context "with directories" do
      let!(:test_keg) do
        a = HOMEBREW_CELLAR/"a"/"1.0"
        (a/"lib"/"foo").mkpath

        described_class.new(a)
      end

      it "removes broken symlinks that conflict" do
        link = HOMEBREW_PREFIX/"lib"/"foo"
        link.parent.mkpath
        link.make_symlink(nonexistent)

        test_keg.link

        expect(link).to be_a_directory
      end
    end
  end

  describe "#uninstall" do
    def write_aliases(keg, names)
      (keg/"INSTALL_RECEIPT.json").write({ aliases: names }.to_json)
    end

    it "does not remove a Keg during a dry run" do
      expect { keg.uninstall(dry_run: true) }.not_to change(keg, :exist?).from(true)
    end

    context "with a versioned opt alias pointing at a newer keg" do
      let!(:new_keg) { setup_test_keg("foo", "2.0") }

      let(:owned_alias) { HOMEBREW_PREFIX/"opt/foo@1.0" }

      let(:stale_alias) { HOMEBREW_PREFIX/"opt/foo@0" }

      before do
        write_aliases(keg, ["foo@1.0"])

        owned_alias.parent.mkpath
        owned_alias.make_relative_symlink(HOMEBREW_CELLAR/"foo/2.0")
        stale_alias.make_relative_symlink(HOMEBREW_CELLAR/"foo/2.0")

        keg.uninstall
      end

      it "keeps the alias", :aggregate_failures do
        expect(owned_alias).to be_a_symlink
        expect(owned_alias.realpath).to eq((HOMEBREW_CELLAR/"foo/2.0").realpath)
        expect(stale_alias).not_to be_a_symlink

        new_keg.uninstall
        expect(owned_alias).not_to be_a_symlink
      end
    end

    context "with a versioned opt alias pointing at the uninstalled keg" do
      before { write_aliases(keg, ["foo@1.0"]) }

      it "removes the alias" do
        alias_link = HOMEBREW_PREFIX/"opt/foo@1.0"
        alias_link.parent.mkpath
        alias_link.make_relative_symlink(HOMEBREW_CELLAR/"foo/1.0")

        keg.uninstall

        expect(alias_link).not_to be_a_symlink
      end
    end

    context "with a versioned opt alias owned by a newer keg" do
      before do
        new_keg = setup_test_keg("foo", "2.0")
        write_aliases(keg, ["foo@1"])
        write_aliases(new_keg, ["foo@2"])
      end

      it "keeps the alias" do
        alias_link = HOMEBREW_PREFIX/"opt/foo@2"
        alias_link.parent.mkpath
        alias_link.make_relative_symlink(HOMEBREW_CELLAR/"foo/2.0")

        keg.uninstall

        expect(alias_link).to be_a_symlink
      end
    end
  end

  describe "#aliases" do
    it "ignores tab aliases that would escape `opt`" do
      (keg/"INSTALL_RECEIPT.json").write({ aliases: ["../bin/hiworld", "..", ".", "", "foo@1.0"] }.to_json)
      expect(keg.aliases).to eq(["foo@1.0"])
    end
  end

  describe "#optlink" do
    it "removes a stale versioned alias link" do
      setup_test_keg("foo", "0.9")
      stale_alias = HOMEBREW_PREFIX/"opt/foo@0"
      stale_alias.make_relative_symlink(HOMEBREW_CELLAR/"foo/0.9")

      keg.optlink

      expect(stale_alias).not_to exist
    end

    it "preserves the opt link for a versioned Formula" do
      versioned_keg = setup_test_keg("foo@1", "1.0")
      versioned_keg.optlink

      keg.optlink

      expect(versioned_keg).to be_optlinked
    end

    describe "opt linking" do
      let(:oldname_opt_record) { HOMEBREW_PREFIX/"opt/oldfoo" }

      let(:keg_record) { HOMEBREW_CELLAR/"foo"/"2.0" }

      before do
        oldname_opt_record.make_relative_symlink(HOMEBREW_CELLAR/"foo/1.0")

        (keg_record/"bin").mkpath
      end

      it "creates an opt link", :aggregate_failures do
        keg = described_class.new(keg_record)
        keg.optlink
        expect(keg_record).to eq(Utils::Path.resolved_path(oldname_opt_record))
        keg.uninstall
        expect(oldname_opt_record).not_to be_a_symlink
      end
    end

    it "doesn't fail if already opt-linked" do
      keg.opt_record.make_relative_symlink Pathname.new(keg)
      keg.optlink
      expect(keg).to be_optlinked
    end

    it "replaces an existing directory" do
      keg.opt_record.mkpath
      keg.optlink
      expect(keg).to be_optlinked
    end

    it "replaces an existing file" do
      keg.opt_record.parent.mkpath
      keg.opt_record.write("foo")
      keg.optlink
      expect(keg).to be_optlinked
    end
  end

  describe "#relativize_prefix_symlinks!" do
    let(:keg_path) { HOMEBREW_CELLAR/"foo/1.0" }

    context "with absolute symlinks into the prefix and cellar" do
      before do
        (HOMEBREW_PREFIX/"opt/bar/lib").mkpath
        touch keg_path/"bin/hiworld"
        ln_s keg_path/"bin/hiworld", keg_path/"bin/self"
        ln_s HOMEBREW_PREFIX/"opt/bar/lib", keg_path/"bin/other"
        ln_s "/usr/bin/true", keg_path/"bin/system"

        keg.relativize_prefix_symlinks!
      end

      it "rewrites the symlinks as relative links", :aggregate_failures do
        expect((keg_path/"bin/self").readlink).to eq Pathname("hiworld")
        expect((keg_path/"bin/other").readlink).to eq Pathname("../../../../opt/bar/lib")
        expect((keg_path/"bin/system").readlink).to eq Pathname("/usr/bin/true")
      end
    end

    it "retargets symlinks from the prefix a bottle was built for" do
      ln_s "/build/prefix/Cellar/foo/1.0/bin/hiworld", keg_path/"bin/built"

      keg.relativize_prefix_symlinks!(prefix: "/build/prefix", cellar: "/build/prefix/Cellar")

      expect((keg_path/"bin/built").readlink).to eq Pathname("hiworld")
    end
  end

  describe "#absolute_symlinks?" do
    let(:keg_path) { HOMEBREW_CELLAR/"foo/1.0" }

    it "is true with an absolute symlink" do
      ln_s "/usr/bin/true", keg_path/"bin/system"

      expect(keg.absolute_symlinks?).to be true
    end

    it "is false with only relative symlinks" do
      ln_s "hiworld", keg_path/"bin/self"

      expect(keg.absolute_symlinks?).to be false
    end
  end

  describe "#delete_node_gyp_debris!" do
    context "with both node-gyp output and shipped objects" do
      let(:keg_path) { HOMEBREW_CELLAR/"foo/1.0" }

      let(:module_dir) { keg_path/"libexec/lib/node_modules/foo" }

      let(:build_dir) { module_dir/"build/Release" }

      before do
        write_test_file(build_dir/"obj.target/foo/binding.o", "")
        touch [build_dir/"addon.node", build_dir/"binding.d", build_dir/"leveldb.a"]
        write_test_file(module_dir/"lib/shipped.a", "")
        touch module_dir/"lib/shipped.o"
        write_test_file(module_dir/"test/obj.target/fixture.txt", "")
        write_test_file(keg_path/"lib/crt1.o", "")
      end

      it "deletes intermediate node-gyp objects but keeps addons and other objects", :aggregate_failures do
        keg.delete_node_gyp_debris!
        expect([build_dir/"obj.target", build_dir/"binding.d", build_dir/"leveldb.a"]).to all(satisfy { |path|
          !path.exist?
        })
        expect([
          build_dir/"addon.node", module_dir/"lib/shipped.a", module_dir/"lib/shipped.o",
          module_dir/"test/obj.target", keg_path/"lib/crt1.o"
        ]).to all(exist)
      end
    end

    it "keeps directories that share an intermediate object's extension" do
      fixture = HOMEBREW_CELLAR/"foo/1.0/libexec/lib/node_modules/foo/build/Release/name.d"
      fixture.mkpath
      touch fixture/"name.txt"

      keg.delete_node_gyp_debris!

      expect(fixture).to exist
    end
  end

  describe "#strip_node_gyp_addons!" do
    let(:addon) { HOMEBREW_CELLAR/"foo/1.0/libexec/lib/node_modules/foo/build/Release/addon.node" }

    before do
      addon.dirname.mkpath
      addon.write "unstripped"
      allow(keg).to receive(:which).with("strip").and_return(Pathname("/usr/bin/strip"))
    end

    context "when strip succeeds" do
      before do
        allow(SystemCommand).to receive(:quiet_system) do |*command|
          File.write(command.fetch(3), "stripped")
          true
        end

        keg.strip_node_gyp_addons!
      end

      it "replaces addons under node_modules" do
        expect(addon.read).to eq "stripped"
      end
    end

    it "leaves addons untouched when strip fails" do
      allow(SystemCommand).to receive(:quiet_system).and_return(false)

      keg.strip_node_gyp_addons!

      expect(addon.read).to eq "unstripped"
    end

    context "with stripped addons" do
      before do
        allow(SystemCommand).to receive(:quiet_system) do |*command|
          File.write(command.fetch(3), "stripped")
          true
        end
      end

      it "re-signs the addons" do
        expect(keg).to receive(:codesign_patched_binaries).with([addon])

        keg.strip_node_gyp_addons!
      end
    end

    it "does not re-sign addons when strip fails" do
      allow(SystemCommand).to receive(:quiet_system).and_return(false)

      expect(keg).to receive(:codesign_patched_binaries).with([])

      keg.strip_node_gyp_addons!
    end
  end

  describe "#homebrew_created_file?" do
    test_each_hash({
      "homebrew.foo.plist"    => true,
      "homebrew.foo.service"  => true,
      "homebrew.foo.timer"    => true,
      "readme.txt"            => false,
      "com.example.foo.plist" => false,
    }) do |filename, created|
      it "classifies #{filename} as a Homebrew service file: #{created}" do
        expect(keg.homebrew_created_file?(Pathname.new(filename))).to be(created)
      end
    end

    it "identifies canonical Homebrew service files" do
      service_files = %w[sh.brew.foo.plist sh.brew.foo.service sh.brew.foo.timer].map { |file| Pathname(file) }

      expect(service_files.map { |file| keg.homebrew_created_file?(file) }).to all(be(true))
    end
  end

  specify "#link and #unlink", :aggregate_failures do
    expect(keg).not_to be_linked
    keg.link
    expect(keg).to be_linked
    keg.unlink
    expect(keg).not_to be_linked
  end
end
