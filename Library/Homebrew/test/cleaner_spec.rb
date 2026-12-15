# typed: true
# frozen_string_literal: true

require "cleaner"
require "formula"

RSpec.describe Cleaner do
  include FileUtils

  describe "#clean" do
    subject(:cleaner) { described_class.new(f) }

    let(:f) do
      formula("cleaner_test", url: "foo-1.0")
    end

    before do
      f.prefix.mkpath
    end

    context "with installed executables and libraries" do
      before do
        f.bin.mkpath
        f.lib.mkpath

        if OS.mac?
          cp "#{TEST_FIXTURE_DIR}/mach/a.out", f.bin
          cp Dir["#{TEST_FIXTURE_DIR}/mach/*.dylib"], f.lib
        elsif OS.linux?
          cp "#{TEST_FIXTURE_DIR}/elf/hello", f.bin
          cp Dir["#{TEST_FIXTURE_DIR}/elf/libhello.so.0"], f.lib
        end
      end

      it "cleans Mach-O files", :aggregate_failures, :needs_macos do
        cleaner.clean
        expect((f.bin/"a.out").stat.mode).to eq(0100555)
        %w[fat.dylib x86_64.dylib i386.dylib].each { |name| expect((f.lib/name).stat.mode).to eq(0100444) }
      end

      it "cleans ELF files", :aggregate_failures, :needs_linux do
        cleaner.clean
        expect((f.bin/"hello").stat.mode).to eq(0100555)
        expect((f.lib/"libhello.so.0").stat.mode).to eq(0100555)
      end
    end

    it "prunes the prefix if it is empty" do
      cleaner.clean
      expect(f.prefix).not_to be_a_directory
    end

    it "prunes empty directories", :aggregate_failures do
      subdir = f.bin/"subdir"
      subdir.mkpath

      cleaner.clean

      expect(f.bin).not_to be_a_directory
      expect(subdir).not_to be_a_directory
    end

    context "when its target was pruned before" do
      let!(:dir) { f.prefix/"b" }

      let!(:symlink) { f.prefix/"a" }

      before do
        dir.mkpath
        ln_s dir.basename, symlink

        cleaner.clean
      end

      it "removes a symlink", :aggregate_failures do
        expect(dir).not_to exist
        expect(symlink).not_to be_a_symlink
        expect(symlink).not_to exist
      end
    end

    context "with symlinks pointing to an empty directory" do
      let!(:dir) { f.prefix/"b" }

      let!(:symlink) { f.prefix/"c" }

      before do
        dir.mkpath
        ln_s dir.basename, symlink

        cleaner.clean
      end

      it "removes the symlinks", :aggregate_failures do
        expect(dir).not_to exist
        expect(symlink).not_to be_a_symlink
        expect(symlink).not_to exist
      end
    end

    it "removes broken symlinks" do
      symlink = f.prefix/"symlink"
      ln_s "target", symlink

      cleaner.clean

      expect(symlink).not_to be_a_symlink
    end

    it "removes '.la' files" do
      file = f.lib/"foo.la"

      file.dirname.mkpath
      touch file

      cleaner.clean

      expect(file).not_to exist
    end

    it "removes 'perllocal' files" do
      file = f.lib/"perl5/darwin-thread-multi-2level/perllocal.pod"

      file.dirname.mkpath
      touch file

      cleaner.clean

      expect(file).not_to exist
    end

    it "removes '.packlist' files" do
      file = f.lib/"perl5/darwin-thread-multi-2level/auto/test/.packlist"

      file.dirname.mkpath
      touch file

      cleaner.clean

      expect(file).not_to exist
    end

    it "removes 'charset.alias' files" do
      file = f.lib/"charset.alias"

      file.dirname.mkpath
      touch file

      cleaner.clean

      expect(file).not_to exist
    end

    context "with Info index files" do
      let!(:file) { f.info/"dir" }

      let!(:arch_file) { f.info/"i686-elf/dir" }

      let!(:name_file) { f.info/f.name/"dir" }

      before do
        file.dirname.mkpath
        arch_file.dirname.mkpath
        name_file.dirname.mkpath

        touch file
        touch arch_file
      end

      it "removes 'info/**/dir' files except for 'info/<name>/dir'" do
        touch name_file

        cleaner.clean

        expect([file, arch_file, name_file]).to match([not_to_exist, not_to_exist, exist])
      end
    end

    context "with a direct URL record" do
      let(:dir) { f.lib/"python3.12/site-packages/test.dist-info" }

      let!(:file) { dir/"direct_url.json" }

      let!(:unrelated_file) { dir/"METADATA" }

      let!(:unrelated_dir_file) { f.lib/"direct_url.json" }

      before do
        dir.mkpath
        touch file
        touch unrelated_file
      end

      it "removes '*.dist-info/direct_url.json' files" do
        touch unrelated_dir_file

        cleaner.clean

        expect([file, unrelated_file, unrelated_dir_file]).to match([not_to_exist, exist, exist])
      end
    end

    context "with a package file record" do
      let(:dir) { f.lib/"python3.12/site-packages/test.dist-info" }

      let!(:file) { dir/"RECORD" }

      let!(:unrelated_file) { dir/"METADATA" }

      let!(:unrelated_dir_file) { f.lib/"RECORD" }

      before do
        dir.mkpath
        touch file
        touch unrelated_file
      end

      it "removes '*.dist-info/RECORD' files" do
        touch unrelated_dir_file

        cleaner.clean

        expect([file, unrelated_file, unrelated_dir_file]).to match([not_to_exist, exist, exist])
      end
    end

    it "modifies '*.dist-info/INSTALLER' files" do
      file = f.lib/"python3.12/site-packages/test.dist-info/INSTALLER"
      file.dirname.mkpath
      file.write "pip\n"

      cleaner.clean

      expect(file.read).to eq "brew\n"
    end
  end

  describe "::skip_clean" do
    def stub_formula_skip_clean(skip_paths)
      formula("cleaner_test") do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"

        skip_clean skip_paths
      end
    end

    it "adds paths that should be skipped" do
      f = stub_formula_skip_clean("bin")
      f.bin.mkpath

      described_class.new(f).clean

      expect(f.bin).to be_a_directory
    end

    it "also skips empty sub-directories under the added paths" do
      f = stub_formula_skip_clean("bin")
      subdir = f.bin/"subdir"
      subdir.mkpath

      described_class.new(f).clean

      expect([f.bin, subdir]).to all(be_a_directory)
    end

    context "with broken symlinks" do
      let(:f) { stub_formula_skip_clean("symlink") }

      it "allows skipping them" do
        f.prefix.mkpath
        symlink = f.prefix/"symlink"
        ln_s "target", symlink

        described_class.new(f).clean

        expect(symlink).to be_a_symlink
      end
    end

    context "with symlinks pointing to an empty directory" do
      let(:f) { stub_formula_skip_clean("c") }

      let!(:dir) { f.prefix/"b" }

      let!(:symlink) { f.prefix/"c" }

      before do
        dir.mkpath
        ln_s dir.basename, symlink

        described_class.new(f).clean
      end

      it "allows skipping the symlinks", :aggregate_failures do
        expect(dir).not_to exist
        expect(symlink).to be_a_symlink
        expect(symlink).not_to exist
      end
    end

    context "with symlinks whose targets were pruned earlier" do
      let(:f) { stub_formula_skip_clean("a") }

      let!(:dir) { f.prefix/"b" }

      let!(:symlink) { f.prefix/"a" }

      before do
        dir.mkpath
        ln_s dir.basename, symlink

        described_class.new(f).clean
      end

      it "allows skipping the symlinks", :aggregate_failures do
        expect(dir).not_to exist
        expect(symlink).to be_a_symlink
        expect(symlink).not_to exist
      end
    end

    context "with .la files" do
      let(:f) { stub_formula_skip_clean(:la) }

      it "allows skipping them" do
        file = f.lib/"foo.la"

        f.lib.mkpath
        touch file

        described_class.new(f).clean

        expect(file).to exist
      end
    end

    it "allows skipping sub-directories" do
      f = stub_formula_skip_clean("lib/subdir")

      dir = f.lib/"subdir"

      dir.mkpath

      described_class.new(f).clean

      expect(dir).to be_a_directory
    end

    context "with paths relative to the prefix" do
      let(:f) { stub_formula_skip_clean("bin/a") }

      let!(:dir1) { f.bin/"a" }

      it "allows skipping the paths" do
        dir2 = f.lib/"bin/a"

        dir1.mkpath
        dir2.mkpath

        described_class.new(f).clean

        expect([dir1, dir2]).to match([exist, not_to_exist])
      end
    end
  end
end
