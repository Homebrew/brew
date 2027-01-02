# typed: true
# frozen_string_literal: true

require "cleaner"
require "formula"

RSpec.describe Cleaner do
  include FileUtils

  describe "#clean" do
    subject(:cleaner) { described_class.new(f) }

    sig { returns(Formula) }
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

      it "cleans files", :aggregate_failures do
        cleaner.clean

        if OS.mac?
          expect((f.bin/"a.out").stat.mode).to eq(0100555)
          expect((f.lib/"fat.dylib").stat.mode).to eq(0100444)
          expect((f.lib/"x86_64.dylib").stat.mode).to eq(0100444)
          expect((f.lib/"i386.dylib").stat.mode).to eq(0100444)
        elsif OS.linux?
          expect((f.bin/"hello").stat.mode).to eq(0100555)
          expect((f.lib/"libhello.so.0").stat.mode).to eq(0100555)
        end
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

    it "removes a symlink when its target was pruned before", :aggregate_failures do
      dir = f.prefix/"b"
      symlink = f.prefix/"a"

      dir.mkpath
      ln_s dir.basename, symlink

      cleaner.clean

      expect(dir).not_to exist
      expect(symlink).not_to be_a_symlink
      expect(symlink).not_to exist
    end

    it "removes symlinks pointing to an empty directory", :aggregate_failures do
      dir = f.prefix/"b"
      symlink = f.prefix/"c"

      dir.mkpath
      ln_s dir.basename, symlink

      cleaner.clean

      expect(dir).not_to exist
      expect(symlink).not_to be_a_symlink
      expect(symlink).not_to exist
    end

    it "removes broken symlinks" do
      symlink = f.prefix/"symlink"
      ln_s "target", symlink

      cleaner.clean

      expect(symlink).not_to be_a_symlink
    end

    it "reports the permissions it fixes when debugging", :every_os do
      file = f.bin/"foo"
      file.dirname.mkpath
      touch file
      file.chmod 0644
      allow(Context).to receive(:current).and_return(Context::ContextStruct.new(debug: true))

      expect { cleaner.clean }
        .to output(/Fixing #{Regexp.escape(file.to_s)} permissions from 644 to 444/).to_stderr
    end

    context "with a Node dependency" do
      let(:f) do
        formula("cleaner_test") do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          depends_on "node"
          skip_clean "libexec/vendor"
        end
      end

      it "rewrites the shebangs of scripts to use the dependency" do
        script = write_test_file(f.libexec/"cli.js", "#!/usr/bin/env node\n")

        cleaner.clean

        expect(script.read).to eq "#!#{HOMEBREW_PREFIX}/opt/node/bin/node\n"
      end

      it "keeps the shebangs of scripts that are skipped from cleaning" do
        script = write_test_file(f.libexec/"vendor/cli.js", "#!/usr/bin/env node\n")

        cleaner.clean

        expect(script.read).to eq "#!/usr/bin/env node\n"
      end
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

    context "with cached gems" do
      let(:installed_gem) { f.libexec/"cache/foo-1.0.gem" }

      let(:uninstalled_gem) { f.libexec/"cache/bar-1.0.gem" }

      let(:bundled_gem) { f.lib/"ruby/gems/4.0.0/cache/foo-1.0.gem" }

      before do
        [installed_gem, uninstalled_gem, bundled_gem].each do |file|
          file.dirname.mkpath
          touch file
        end
        [f.libexec, f.lib/"ruby/gems/4.0.0"].each do |gem_home|
          (gem_home/"specifications").mkpath
          touch gem_home/"specifications/foo-1.0.gemspec"
        end
      end

      it "only removes 'libexec/cache/*.gem' files for installed gems" do
        cleaner.clean

        expect([installed_gem, uninstalled_gem, bundled_gem]).to match([not_to_exist, exist, exist])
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

    it "allows skipping broken symlinks" do
      f = stub_formula_skip_clean("symlink")
      f.prefix.mkpath
      symlink = f.prefix/"symlink"
      ln_s "target", symlink

      described_class.new(f).clean

      expect(symlink).to be_a_symlink
    end

    it "allows skipping symlinks pointing to an empty directory", :aggregate_failures do
      f = stub_formula_skip_clean("c")
      dir = f.prefix/"b"
      symlink = f.prefix/"c"

      dir.mkpath
      ln_s dir.basename, symlink

      described_class.new(f).clean

      expect(dir).not_to exist
      expect(symlink).to be_a_symlink
      expect(symlink).not_to exist
    end

    it "allows skipping symlinks whose target was pruned before", :aggregate_failures do
      f = stub_formula_skip_clean("a")
      dir = f.prefix/"b"
      symlink = f.prefix/"a"

      dir.mkpath
      ln_s dir.basename, symlink

      described_class.new(f).clean

      expect(dir).not_to exist
      expect(symlink).to be_a_symlink
      expect(symlink).not_to exist
    end

    it "allows skipping '.la' files" do
      f = stub_formula_skip_clean(:la)

      file = f.lib/"foo.la"

      f.lib.mkpath
      touch file

      described_class.new(f).clean

      expect(file).to exist
    end

    it "allows skipping cached gems" do
      f = stub_formula_skip_clean("libexec/cache")

      file = f.libexec/"cache/foo-1.0.gem"

      [file, f.libexec/"specifications/foo-1.0.gemspec"].each do |path|
        path.dirname.mkpath
        touch path
      end

      described_class.new(f).clean

      expect(file).to exist
    end

    it "allows skipping sub-directories" do
      f = stub_formula_skip_clean("lib/subdir")

      dir = f.lib/"subdir"

      dir.mkpath

      described_class.new(f).clean

      expect(dir).to be_a_directory
    end

    it "allows skipping paths relative to prefix" do
      f = stub_formula_skip_clean("bin/a")

      dir1 = f.bin/"a"
      dir2 = f.lib/"bin/a"

      dir1.mkpath
      dir2.mkpath

      described_class.new(f).clean

      expect([dir1, dir2]).to match([exist, not_to_exist])
    end
  end
end
