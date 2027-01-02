# typed: true
# frozen_string_literal: true

require "test/support/fixtures/testball"
require "cleanup"
require "utils/autoremove"
require "cask/cache"
require "uninstall"
require "fileutils"

RSpec.describe Homebrew::Cleanup do
  sig { returns(Homebrew::Cleanup) }
  subject(:cleanup) { described_class.new }

  def ds_store = HOMEBREW_CELLAR/".DS_Store"

  # `Cleanup.skip_clean_formula?` memoises this list for the whole process, so every example must set the same value.
  def no_cleanup_formulae = "skipped-formula,skipped-alias"
  let(:lock_file) { Pathname.new("#{HOMEBREW_LOCKS}/foo") }

  before do
    FileUtils.touch ds_store
    FileUtils.touch lock_file
    FileUtils.mkdir_p HOMEBREW_LIBRARY/"Homebrew/vendor"
    FileUtils.touch HOMEBREW_LIBRARY/"Homebrew/vendor/portable-ruby-version"
  end

  after do
    FileUtils.rm_f ds_store
    FileUtils.rm_f lock_file
    FileUtils.rm_rf HOMEBREW_LIBRARY/"Homebrew"
  end

  describe "#cleanup_portable_ruby" do
    let(:ruby) { mktmpdir/"ruby" }
    let(:vendor_dir) { HOMEBREW_LIBRARY/"Homebrew/vendor" }
    let(:portable_ruby) { vendor_dir/"portable-ruby"/RUBY_VERSION }

    before do
      ENV.delete("HOMEBREW_FORCE_VENDOR_RUBY")
      (vendor_dir/"portable-ruby-version").write RUBY_VERSION
      (vendor_dir/"bundle/ruby").mkpath
      portable_ruby.mkpath
      allow(cleanup).to receive(:system_ruby_candidates).and_return([ruby])
      allow(SystemCommand).to receive(:quiet_system).and_return(true)
    end

    it "keeps Portable Ruby when the only usable Ruby is linked from the Cellar" do
      ruby.make_symlink(write_test_file(HOMEBREW_CELLAR/"ruby/4.0.10/bin/ruby", ""))

      cleanup.cleanup_portable_ruby

      expect(portable_ruby).to exist
    end

    it "removes Portable Ruby when an independent Ruby is usable" do
      ruby.write ""

      cleanup.cleanup_portable_ruby

      expect(portable_ruby).not_to exist
    end
  end

  describe "#cleanup_path" do
    it "counts a removed path as freed disk space" do
      contents = "stale"
      path = mktmpdir/"stale"
      path.write contents

      cleanup.cleanup_path(path) { path.unlink }

      expect(cleanup.disk_cleanup_size).to eq(contents.bytesize)
    end
  end

  describe "#cleanup_unreferenced_downloads", :aggregate_failures do
    let(:cache) { mktmpdir }
    let(:download) { write_test_file(cache/"downloads/archive.zip", "archive") }
    let(:first) { cache/"first.zip" }
    let(:second) { cache/"second.zip" }

    test_each([false, true]) do |dry_run|
      context "with dry_run=#{dry_run}" do
        it "reports an orphaned download" do
          output = StringIO.new
          cleaner = described_class.new(cache:, dry_run:, output:)
          size = download.size

          cleaner.cleanup_unreferenced_downloads

          expect(output.string).to include(download.to_s)
          expect(cleaner.disk_cleanup_size).to eq(size)
          expect(download.exist?).to eq(dry_run)
        end

        it "reports a stale download once, with its size" do
          output = StringIO.new
          cleaner = described_class.new(cache:, dry_run:, days: 0, output:)
          first.make_symlink(download)
          size = download.abv

          cleaner.cleanup_cache([{ path: first, type: nil }])

          expect(output.string.lines.size).to eq(1)
          expect(output.string).to include(download.to_s, size)
          expect(first.symlink?).to eq(dry_run)
        end

        it "counts a shared download only after its last link goes" do
          cleaner = described_class.new(cache:, dry_run:, days: 0)
          first.make_symlink(download)
          second.make_symlink(download)
          size = download.size

          cleaner.cleanup_cache([{ path: first, type: nil }])
          expect(cleaner.disk_cleanup_size).to eq(0)
          expect(download).to exist

          cleaner.cleanup_cache([{ path: second, type: nil }])
          expect(cleaner.disk_cleanup_size).to eq(size)
          expect(download.exist?).to eq(dry_run)
        end
      end
    end

    it "retries a directory that could not be removed without counting it twice" do
      directory = cache/"downloads/partial"
      write_test_file(directory/"file", "data")
      cleaner = described_class.new(cache:)
      allow(FileUtils).to receive(:rm_rf).and_call_original
      allow(FileUtils).to receive(:rm_rf).with(directory).and_return(nil)

      cleaner.cleanup_unreferenced_downloads
      expect(cleaner.disk_cleanup_size).to eq(0)

      allow(FileUtils).to receive(:rm_rf).with(directory).and_call_original
      cleaner.cleanup_unreferenced_downloads
      expect(directory).not_to exist
    end

    it "skips incomplete downloads during a dry run" do
      incomplete = write_test_file(cache/"downloads/archive.incomplete", "partial")
      output = StringIO.new
      cleaner = described_class.new(cache:, dry_run: true, output:)

      cleaner.cleanup_unreferenced_downloads

      expect(output.string).to be_empty
      expect(incomplete).to exist
    end
  end

  describe "#cleanup_lockfiles" do
    it "preserves active locks" do
      lock_file.open(File::RDWR) do |file|
        file.flock(File::LOCK_EX | File::LOCK_NB)

        cleanup.cleanup_lockfiles

        expect(lock_file).to exist
      end
    end

    context "when a symlink replaces a lock before opening" do
      before do
        allow(lock_file).to receive(:readable?) do
          lock_file.unlink
          lock_file.make_symlink(ds_store)
          true
        end

        cleanup.cleanup_lockfiles(lock_file)
      end

      it "skips the lock" do
        expect(lock_file).to be_a_symlink
      end
    end

    context "when a new lock is acquired after opening the original" do
      before do
        allow(File).to receive(:open).and_wrap_original do |original, *args, &block|
          original.call(*args) do |file|
            lock_file.unlink
            original.call(lock_file, File::RDWR | File::CREAT) do |replacement|
              replacement.flock(File::LOCK_EX | File::LOCK_NB)
              block.call(file)
            end
          end
        end

        cleanup.cleanup_lockfiles(lock_file)
      end

      it "preserves the replacement" do
        expect(lock_file).to exist
      end
    end

    it "ignores lock files deleted before they are opened" do
      allow(lock_file).to receive(:readable?) do
        lock_file.unlink
        true
      end

      expect { cleanup.cleanup_lockfiles(lock_file) }.not_to raise_error
    end
  end

  def expect_formula_cleanup(formula, stale_path, **options)
    expect_any_instance_of(described_class).to receive(:cleanup_formula) do |cleanup, package, **kwargs|
      expect(package).to be(formula)
      expect(kwargs).to eq(options) unless options.empty?
      cleanup.cleanup_path(stale_path) do
        yield if block_given?
        stale_path.unlink
      end
    end
  end

  describe "::install_formula_clean!" do
    it "does not report a formula when nothing was cleaned", :aggregate_failures do
      formula = Testball.new

      allow(described_class).to receive(:install_cleanup_formulae).with([formula]).and_return([formula])
      expect_any_instance_of(described_class).to receive(:cleanup_formula).with(formula, quiet: true)

      ENV["HOMEBREW_NO_ENV_HINTS"] = "1"
      expect { described_class.install_formula_clean!(formula) }.not_to output.to_stdout
    end

    context "with a stale download" do
      let(:test_formula) { Testball.new }

      let(:stale_path) { mktmpdir/"testball--0.0" }

      before do
        stale_path.write "stale"
        allow(described_class).to receive(:install_cleanup_formulae).with([test_formula]).and_return([test_formula])
        ENV["HOMEBREW_NO_ENV_HINTS"] = "1"
      end

      it "reports the formula being cleaned", :aggregate_failures do
        expect_formula_cleanup(test_formula, stale_path, quiet: true)
        expect { described_class.install_formula_clean!(test_formula) }.to output(<<~EOS).to_stdout
          ==> Running `brew cleanup testball`...
          Removing: #{stale_path}... (#{stale_path.abv})
        EOS
      end
    end
  end

  describe "::install_clean!" do
    def expect_cask_and_cache_cleanup(cask)
      expect_any_instance_of(described_class).to receive(:cleanup_cask).with(cask, cleanup_unreferenced: false)
      expect_any_instance_of(described_class).to receive(:cleanup_cache_db).with(no_args)
      expect_any_instance_of(described_class).to receive(:cleanup_unreferenced_downloads).with(no_args)
    end

    it "prints the cleanup heading when only an orphaned download is removed" do
      formula = Testball.new
      ENV["HOMEBREW_NO_ENV_HINTS"] = "1"
      allow(described_class).to receive(:install_cleanup_formulae).and_return([formula])
      allow_any_instance_of(described_class).to receive(:cleanup_formula)
      download = write_test_file(HOMEBREW_CACHE/"downloads/archive.zip", "archive")

      expect { described_class.install_clean!(formulae: [formula]) }.to output(<<~EOS).to_stdout
        ==> Cleanup
        Removing: #{download}... (#{download.abv})
      EOS
    end

    context "with no stale downloads" do
      let(:formula) { Testball.new }

      let(:cask) { Cask::Cask.new("local-caffeine") }

      before do
        allow(described_class).to receive(:install_cleanup_formulae).with([formula]).and_return([formula])
        ENV["HOMEBREW_NO_ENV_HINTS"] = "1"
      end

      it "does not report formulae or casks", :aggregate_failures, :cask do
        expect(Utils).to receive(:parallel_map).with([formula, cask]).and_call_original
        expect_any_instance_of(described_class).to receive(:cleanup_formula)
          .with(formula, quiet: true, cache_db: false, cleanup_unreferenced: false)
        expect_cask_and_cache_cleanup(cask)
        expect { described_class.install_clean!(formulae: [formula], casks: [cask]) }.not_to output.to_stdout
      end
    end

    context "with a stale download for an installed formula" do
      let(:formula) { Testball.new }

      let(:cask) { Cask::Cask.new("local-caffeine") }

      let(:stale_path) { mktmpdir/"testball--0.0" }

      before do
        ENV["HOMEBREW_NO_ENV_HINTS"] = "1"

        stale_path.write "stale"

        allow(described_class).to receive(:install_cleanup_formulae).with([formula]).and_return([formula])
      end

      it "reports cleanup paths in real time without package headings", :aggregate_failures, :cask do
        expect_formula_cleanup(formula, stale_path) do
          expect($stdout.string).to include("Removing: #{stale_path}...")
        end
        expect_cask_and_cache_cleanup(cask)
        expect { described_class.install_clean!(formulae: [formula], casks: [cask]) }.to output(<<~EOS).to_stdout
          ==> Cleanup
          Removing: #{stale_path}... (#{stale_path.abv})
        EOS
      end
    end
  end

  describe "::skip_clean_formula?" do
    before { ENV["HOMEBREW_NO_CLEANUP_FORMULAE"] = no_cleanup_formulae }

    it "is true for a formula listed by name" do
      skipped = formula("skipped-formula", url: "https://brew.sh/skipped-formula-1.0.tar.gz")

      expect(described_class.skip_clean_formula?(skipped)).to be(true)
    end

    it "is true for a formula listed by alias" do
      aliased = formula("aliased-formula", url: "https://brew.sh/aliased-formula-1.0.tar.gz")
      allow(aliased).to receive(:aliases).and_return(["skipped-alias"])

      expect(described_class.skip_clean_formula?(aliased)).to be(true)
    end

    it "is false for a formula that is not listed" do
      unlisted = formula("unlisted-formula", url: "https://brew.sh/unlisted-formula-1.0.tar.gz")

      expect(described_class.skip_clean_formula?(unlisted)).to be(false)
    end
  end

  describe "::periodic_clean!" do
    before do
      ENV["HOMEBREW_NO_AUTOREMOVE"] = "1"
      periodic_clean_file = HOMEBREW_CACHE/".cleaned"
      FileUtils.touch periodic_clean_file
      two_months_ago = Time.now - (60 * 24 * 60 * 60)
      File.utime(two_months_ago, two_months_ago, periodic_clean_file.to_s)
    end

    it "only announces the cleanup during a dry run", :aggregate_failures do
      expect { described_class.periodic_clean!(dry_run: true) }
        .to output(/\A==> Would run `brew cleanup` which has not been run in the last \d+ days\n/).to_stdout
      expect(described_class.periodic_clean_due?).to be(true)
    end

    it "runs the cleanup when it is due", :aggregate_failures do
      expect { described_class.periodic_clean! }
        .to output(/\A==> `brew cleanup` has not been run in the last \d+ days, running now\.\.\.\n/).to_stdout
      expect(described_class.periodic_clean_due?).to be(false)
    end
  end

  describe "::dry_run_output" do
    before { ENV["HOMEBREW_NO_AUTOREMOVE"] = "1" }

    it "returns what a full cleanup would remove without removing it", :aggregate_failures do
      incomplete = HOMEBREW_CACHE/"something.incomplete"
      FileUtils.touch incomplete

      expect(described_class.dry_run_output).to include("Would remove: #{incomplete} (")
      expect(incomplete).to exist
    end
  end

  describe "#rm_ds_store" do
    it "ignores .DS_Store files that cannot be deleted", :aggregate_failures do
      read_only = mktmpdir
      FileUtils.touch read_only/".DS_Store"
      read_only.chmod 0555

      expect { cleanup.rm_ds_store([read_only]) }.not_to raise_error
      expect(read_only/".DS_Store").to exist
    ensure
      read_only&.chmod 0755
    end
  end

  describe "::prune?" do
    subject(:path) { HOMEBREW_CACHE/"foo" }

    before do
      path.mkpath
    end

    it "returns true when ctime and mtime < days_default" do
      allow_any_instance_of(Pathname).to receive(:ctime).and_return((DateTime.now - 2).to_time)
      allow_any_instance_of(Pathname).to receive(:mtime).and_return((DateTime.now - 2).to_time)
      expect(described_class.prune?(path, 1)).to be true
    end

    it "returns false when ctime and mtime >= days_default" do
      expect(described_class.prune?(path, 2)).to be false
    end
  end

  describe "::cleanup" do
    it "cleans installed casks during periodic cleanup", :cask do
      cask = Cask::Cask.new("local-caffeine")
      ENV["HOMEBREW_NO_AUTOREMOVE"] = "1"
      allow(Formula).to receive(:installed).and_return([])
      allow(Cask::Caskroom).to receive(:casks).and_return([cask])

      expect(cleanup).to receive(:cleanup_cask)
        .with(cask, ds_store: false, cleanup_unreferenced: false)

      cleanup.clean!(periodic: true)
    end

    it "autoremoves by default" do
      expect(described_class).to receive(:autoremove)

      cleanup.clean!
    end

    it "doesn't autoremove with `HOMEBREW_NO_AUTOREMOVE`" do
      ENV["HOMEBREW_NO_AUTOREMOVE"] = "1"

      expect(described_class).not_to receive(:autoremove)

      cleanup.clean!
    end

    it "warns that `HOMEBREW_AUTOREMOVE` is no longer needed" do
      ENV["HOMEBREW_AUTOREMOVE"] = "1"
      allow(described_class).to receive(:autoremove)

      expect { cleanup.clean! }
        .to output(/You can unset `HOMEBREW_AUTOREMOVE`\.\nTo keep unused dependencies, set/).to_stderr
    end

    it "refuses to clean a formula listed in `HOMEBREW_NO_CLEANUP_FORMULAE`", :aggregate_failures do
      ENV["HOMEBREW_NO_CLEANUP_FORMULAE"] = no_cleanup_formulae
      skipped = formula("skipped-formula", url: "https://brew.sh/skipped-formula-1.0.tar.gz")
      allow(Formulary).to receive(:resolve).with("skipped-formula").and_return(skipped)
      allow(Cask::CaskLoader).to receive(:load).with("skipped-formula")
                                               .and_raise(Cask::CaskUnavailableError.new("skipped-formula"))
      cleanup = described_class.new("skipped-formula")

      expect(cleanup).not_to receive(:cleanup_formula)
      expect { cleanup.clean! }.to output(<<~EOS).to_stderr
        Error: Refusing to clean skipped-formula because it is listed in HOMEBREW_NO_CLEANUP_FORMULAE!
      EOS
    end

    it "removes .DS_Store and lock files" do
      cleanup.clean!

      expect([ds_store, lock_file]).to all(not_to_exist)
    end

    it "doesn't remove anything if `dry_run` is true" do
      described_class.new(dry_run: true).clean!

      expect([ds_store, lock_file]).to all(exist)
    end

    it "removes leftover `.reinstall` kegs in the Cellar" do
      reinstall_keg = HOMEBREW_CELLAR/"foo/1.0.reinstall"
      reinstall_keg.mkpath

      cleanup.clean!

      expect(reinstall_keg).not_to exist
    end

    it "doesn't remove the lock file if it is locked" do
      lock_file.open(File::RDWR | File::CREAT) do |file|
        file.flock(File::LOCK_EX | File::LOCK_NB)
        GC.start

        cleanup.clean!

        expect(lock_file).to exist
      end
    end

    it "cleans up unreferenced downloads once, however many formulae are installed" do
      ENV["HOMEBREW_NO_AUTOREMOVE"] = "1"
      installed = ["foo", "bar", "baz"].map do |name|
        instance_double(Formula, name:, eligible_kegs_for_cleanup: [])
      end
      allow(Formula).to receive(:installed).and_return(installed)

      expect(cleanup).to receive(:cleanup_unreferenced_downloads).once.and_call_original

      cleanup.clean!
    end

    it "doesn't load untrusted installed formulae while cleaning the cache", :aggregate_failures do
      cache_file = HOMEBREW_CACHE/"untrusted--1.0"
      cache_file.write "cached"
      (HOMEBREW_CELLAR/"untrusted/1.0").mkpath

      expect(Formulary).to receive(:from_rack).with(HOMEBREW_CELLAR/"untrusted", from_cache: true)
                                              .and_raise(Homebrew::UntrustedTapError, "untrusted tap")

      expect { cleanup.cleanup_cache([{ path: cache_file, type: nil }]) }
        .to output(/untrusted tap/).to_stderr
      expect(cache_file).to exist
    end

    it "warns once about an untrusted formula with several cache files" do
      cache_files = %w[1.0 2.0].map { |version| HOMEBREW_CACHE/"untrusted-twice--#{version}" }
      cache_files.each { |cache_file| cache_file.write "cached" }
      (HOMEBREW_CELLAR/"untrusted-twice/2.0").mkpath

      allow(Formulary).to receive(:from_rack).with(HOMEBREW_CELLAR/"untrusted-twice", from_cache: true)
                                             .and_raise(Homebrew::UntrustedTapError, "untrusted tap")

      expect { cleanup.cleanup_cache(cache_files.map { |path| { path:, type: nil } }) }
        .to output("Warning: untrusted tap\n").to_stderr
    end

    it "warns once about an untrusted cask with several cache files" do
      Cask::Cache.path.mkpath
      cache_files = %w[1.0 2.0].map { |version| Cask::Cache.path/"untrusted-cask--#{version}.zip" }
      cache_files.each { |cache_file| cache_file.write "cached" }

      allow(Cask::CaskLoader).to receive(:load_from_name).with("untrusted-cask", warn: false)
                                                         .and_raise(Homebrew::UntrustedTapError, "untrusted tap")

      expect { cleanup.cleanup_cache(cache_files.map { |path| { path:, type: :cask } }) }
        .to output("Warning: untrusted tap\n").to_stderr
    end

    it "warns once about an untrusted formula with several cached API sources" do
      cache_files = %w[abc123 def456].map do |git_head|
        HOMEBREW_CACHE/"api-source/thirdparty/homebrew-foo/#{git_head}/Formula/untrusted.rb"
      end
      cache_files.each do |cache_file|
        write_test_file(cache_file, "cached")
      end

      allow(Formulary).to receive(:factory).with("thirdparty/homebrew-foo/untrusted")
                                           .and_raise(Homebrew::UntrustedTapError, "untrusted tap")

      expect { cleanup.cleanup_cache(cache_files.map { |path| { path:, type: :api_source } }) }
        .to output("Warning: untrusted tap\n").to_stderr
    end

    context "when it can't remove a keg" do
      let(:formula_zero_dot_one) { Class.new(Testball) { version "0.1" }.new }
      let(:formula_zero_dot_two) { Class.new(Testball) { version "0.2" }.new }

      before do
        [formula_zero_dot_one, formula_zero_dot_two].each do |f|
          f.brew do
            f.install
          end

          Tab.create(f, DevelopmentTools.default_compiler, :libcxx).write
        end

        allow_any_instance_of(Keg)
          .to receive(:uninstall)
          .and_raise(Errno::EACCES)
      end

      it "doesn't remove any kegs" do
        cleanup.cleanup_formula formula_zero_dot_one
        expect(formula_zero_dot_one.installed_kegs.size).to eq(2)
      end

      it "lists the unremovable kegs" do
        cleanup.cleanup_formula formula_zero_dot_two
        expect(cleanup.unremovable_kegs).to contain_exactly(formula_zero_dot_one.installed_kegs[0])
      end

      it "doesn't count the unremovable kegs as freed disk space" do
        cleanup.cleanup_formula formula_zero_dot_two
        expect(cleanup.disk_cleanup_size).to eq(0)
      end
    end
  end

  describe "::autoremove" do
    subject(:removable_formula) do
      instance_double(Formula, name: "libthai", full_name: "libthai",
                               any_installed_keg: instance_double(Keg, name: "libthai"))
    end

    def removable_keg = removable_formula.any_installed_keg

    before do
      allow(Formula).to receive(:clear_cache)
      allow(Formula).to receive(:installed).and_return([removable_formula])
      allow(Cask::Caskroom).to receive(:casks).and_return([])
      allow(Homebrew::EnvConfig).to receive(:no_cleanup_formulae).and_return([])
      allow(Utils::Autoremove).to receive(:removable_formulae).with([removable_formula],
                                                                    []).and_return([removable_formula])
      allow(InstalledDependents).to receive(:find_some_installed_dependents)
        .with([removable_keg], casks: [], formulae: [removable_formula])
        .and_return([[removable_keg], ["pango"]])
      allow(InstalledDependents).to receive(:prune_stale_dependencies)
    end

    it "prunes stale dependencies from the install receipts of the installed formulae" do
      expect(InstalledDependents).to receive(:prune_stale_dependencies).with([removable_formula], dry_run: true)

      described_class.autoremove(dry_run: true)
    end

    it "does not print or uninstall formulae required by installed dependents", :aggregate_failures do
      expect(Homebrew::Uninstall).not_to receive(:uninstall_kegs)

      expect { described_class.autoremove }.not_to output.to_stdout
    end

    shared_context "with the real autoremove logic" do
      let(:source_built_dep) { installed_formula("cmake") }

      let(:bottled_dep) { installed_formula("cmake", poured: true) }

      def installed_formula(name, poured: false, usable_bottle: true, requested: false, pinned: false,
                            runtime: [], build: [])
        tab = instance_double(Tab, poured_from_bottle: poured, installed_as_dependency?: !requested)
        deps = build.map { |dep| instance_double(Dependency, name: dep.name, build?: true, to_formula: dep) }
        rack = HOMEBREW_CELLAR/name
        rack.mkpath
        keg = instance_double(Keg, name:, tab:, rack:, scheme_and_version: [0, PkgVersion.parse("1.0")])
        instance_double(Formula, name:, full_name: name, possible_names: [name], aliases: [], deps:, pinned?: pinned,
                                 bottled?: usable_bottle, pour_bottle?: true,
                                 installed_runtime_formula_dependencies: [],
                                 installed_runtime_dependency_names: runtime,
                                 any_installed_keg: keg, installed_kegs: [keg])
      end

      def installed_formulae(*formulae)
        allow(Formula).to receive(:installed).and_return(formulae)
      end

      def required_by_installed_dependents(formula)
        allow(InstalledDependents).to receive(:find_some_installed_dependents)
          .and_return([[formula.any_installed_keg], ["dependent"]])
      end

      def listed_in_no_cleanup_formulae(formula)
        allow(Homebrew::EnvConfig).to receive(:no_cleanup_formulae).and_return(formula.name)
        allow(described_class).to receive(:skip_clean_formula?) { |other| other.name == formula.name }
      end

      def needed_by_cask(formula)
        allow(Cask::Caskroom).to receive(:casks).and_return([Cask::CaskLoader.from_content(<<~RUBY)])
          cask "red" do
            depends_on formula: "#{formula.name}"
          end
        RUBY
      end

      before do
        allow(Utils::Autoremove).to receive(:removable_formulae).and_call_original
        allow(InstalledDependents).to receive(:find_some_installed_dependents).and_return(nil)
      end
    end

    context "with the real autoremove logic" do
      include_context "with the real autoremove logic"

      it "removes a bottled runtime dependency only needed by a formula built from source" do
        installed_formulae(installed_formula("bar", runtime: ["foo"]), installed_formula("foo", poured: true))

        expect { described_class.autoremove(dry_run: true) }
          .to output(/Would autoremove 2 unneeded formulae:\nbar\nfoo\n\z/).to_stdout
      end

      it "removes an unused bottle and its build dependency built from source" do
        installed_formulae(installed_formula("app", poured: true, build: [source_built_dep]), source_built_dep)

        expect { described_class.autoremove(dry_run: true) }
          .to output(/Would autoremove 2 unneeded formulae:\napp\ncmake\n\z/).to_stdout
      end

      it "removes an unused formula without a usable bottle and its build dependency" do
        app = installed_formula("app", poured: true, usable_bottle: false, build: [bottled_dep])
        installed_formulae(app, bottled_dep)

        expect { described_class.autoremove(dry_run: true) }
          .to output(/Would autoremove 2 unneeded formulae:\napp\ncmake\n\z/).to_stdout
      end

      it "keeps a source-built dependency used to build a requested bottle" do
        installed_formulae(installed_formula("app", poured: true, requested: true, build: [source_built_dep]),
                           source_built_dep)

        expect { described_class.autoremove(dry_run: true) }.not_to output.to_stdout
      end

      it "keeps a source-built dependency used to build a bottle required by a cask" do
        needed = installed_formula("needed", poured: true, build: [source_built_dep])
        installed_formulae(needed, source_built_dep)
        needed_by_cask(needed)

        expect { described_class.autoremove(dry_run: true) }.not_to output.to_stdout
      end

      it "keeps the build dependency for the next upgrade of a requested source build" do
        installed_formulae(installed_formula("app", requested: true, build: [bottled_dep]), bottled_dep)

        expect { described_class.autoremove(dry_run: true) }.not_to output.to_stdout
      end

      it "keeps the build dependency for the next source upgrade of a runtime dependency" do
        app = installed_formula("app", poured: true, requested: true, runtime: ["dep"])
        installed_formulae(app, installed_formula("dep", build: [source_built_dep]), source_built_dep)

        expect { described_class.autoremove(dry_run: true) }.not_to output.to_stdout
      end

      it "keeps the build dependency of a source-built formula with installed dependents" do
        bar = installed_formula("bar", build: [source_built_dep])
        installed_formulae(bar, source_built_dep)
        required_by_installed_dependents(bar)

        expect { described_class.autoremove(dry_run: true) }.not_to output.to_stdout
      end

      it "keeps the runtime dependency of a bottle with installed dependents" do
        bar = installed_formula("bar", poured: true, runtime: ["libfoo"])
        installed_formulae(bar, installed_formula("libfoo", poured: true))
        required_by_installed_dependents(bar)

        expect { described_class.autoremove(dry_run: true) }.not_to output.to_stdout
      end

      it "keeps an aliased keg required by an installed dependent" do
        bar = installed_formula("bar", poured: true)
        allow(bar.any_installed_keg).to receive(:name).and_return("bar-alias")
        installed_formulae(bar)
        required_by_installed_dependents(bar)

        expect { described_class.autoremove(dry_run: true) }.not_to output.to_stdout
      end

      it "keeps the bottled build dependency of a formula in `HOMEBREW_NO_CLEANUP_FORMULAE`" do
        bar = installed_formula("bar", build: [bottled_dep])
        installed_formulae(bar, bottled_dep)
        listed_in_no_cleanup_formulae(bar)

        expect { described_class.autoremove(dry_run: true) }.not_to output.to_stdout
      end

      it "keeps the bottled build dependency of a source-built formula required by a cask" do
        needed = installed_formula("needed", build: [bottled_dep])
        installed_formulae(needed, bottled_dep)
        needed_by_cask(needed)

        expect { described_class.autoremove(dry_run: true) }.not_to output.to_stdout
      end

      it "keeps unzip for an existing ZIP cask until it is uninstalled", :aggregate_failures, :needs_linux do
        cask = Cask::Cask.new("tool") { url "https://example.org/tool.zip?download=1" }
        unzip = installed_formula("unzip", poured: true)
        installed_formulae(unzip)
        allow(Cask::Caskroom).to receive(:casks).and_return([cask])
        ENV["PATH"] = mktmpdir.to_s

        expect(described_class.autoremovable_formulae(dry_run: true)).to be_empty
        expect(described_class.autoremovable_formulae(dry_run: true, removed_casks: [cask])).to eq([unzip])
      end

      it "keeps a renamed extractor and its dependencies for a URL without an extension" do
        cask = Cask::Cask.new("tool") { url "https://example.org/download" }
        allow(cask).to receive(:tab).and_return(Cask::Tab.new(unpack_dependencies: ["old-extractor"]))
        allow(Cask::Caskroom).to receive(:casks).and_return([cask])
        extractor = installed_formula("extractor", poured: true, runtime: ["libfoo"])
        allow(extractor).to receive(:possible_names).and_return(%w[extractor old-extractor])
        unused = installed_formula("other", poured: true)
        installed_formulae(extractor, installed_formula("libfoo", poured: true), unused)

        expect(described_class.autoremovable_formulae(dry_run: true)).to eq([unused])
      end

      it "uses the explicit container type for a cask with an older receipt" do
        cask = Cask::Cask.new("tool") do
          url "https://example.org/tool.rar"
          container type: :p7zip
        end
        allow(Cask::Caskroom).to receive(:casks).and_return([cask])
        libarchive = installed_formula("libarchive", poured: true)
        installed_formulae(installed_formula("p7zip", poured: true), libarchive)

        expect(described_class.autoremovable_formulae(dry_run: true)).to eq([libarchive])
      end

      it "keeps a pinned bottle and its runtime dependency" do
        installed_formulae(installed_formula("pinned", poured: true, pinned: true, runtime: ["libfoo"]),
                           installed_formula("libfoo", poured: true))

        expect { described_class.autoremove(dry_run: true) }.not_to output.to_stdout
      end

      it "prints how to restore formulae after uninstalling them" do
        foo = installed_formula("foo", poured: true)
        installed_formulae(foo)
        allow(Homebrew::Uninstall).to receive(:uninstall_kegs).and_return([foo.any_installed_keg])

        expect { described_class.autoremove }.to output(<<~EOS).to_stdout
          ==> Autoremoving 1 unneeded formula:
          foo
          Software built outside Homebrew may have used these formulae.
          To restore one and protect it from autoremoval, run `brew install <formula>`.
          Hide these hints with `HOMEBREW_NO_ENV_HINTS=1` (see `man brew`).
        EOS
      end

      it "does not print how to restore formulae with `HOMEBREW_NO_ENV_HINTS`" do
        ENV["HOMEBREW_NO_ENV_HINTS"] = "1"
        foo = installed_formula("foo", poured: true)
        installed_formulae(foo)
        allow(Homebrew::Uninstall).to receive(:uninstall_kegs).and_return([foo.any_installed_keg])

        expect { described_class.autoremove }.not_to output(/brew install/).to_stdout
      end

      it "does not print how to restore formulae when none were uninstalled" do
        installed_formulae(installed_formula("foo", poured: true))
        allow(Homebrew::Uninstall).to receive(:uninstall_kegs).and_return(nil)

        expect { described_class.autoremove }.not_to output(/brew install/).to_stdout
      end
    end

    context "with the real autoremove logic and dependencies shared by a formula and a cask" do
      subject(:find_some_installed_dependents_call) do
        receive(:find_some_installed_dependents)
          .with(anything, casks: [cask], formulae: [formula_dep, cask_dep])
          .and_return(nil)
      end

      include_context "with the real autoremove logic"

      let!(:app) { installed_formula("app", requested: true, runtime: ["formula-dep"]) }

      let!(:formula_dep) { installed_formula("formula-dep", poured: true) }

      let!(:cask_dep) { installed_formula("cask-dep", poured: true) }

      let!(:cask) do
        Cask::CaskLoader.from_content(<<~RUBY)
          cask "red" do
            depends_on formula: "cask-dep"
          end
        RUBY
      end

      before do
        installed_formulae(app, formula_dep, cask_dep)
        allow(Cask::Caskroom).to receive(:casks).and_return([cask])
      end

      it "includes dependencies made unneeded by uninstalling both", :aggregate_failures do
        expect(InstalledDependents).to find_some_installed_dependents_call

        expect do
          described_class.autoremove(dry_run: true, removed_kegs: [app.any_installed_keg], removed_casks: [cask])
        end.to output(/Would autoremove 2 unneeded formulae:\ncask-dep\nformula-dep\n\z/).to_stdout
      end
    end

    context "with the real autoremove logic when a formula has another installed version" do
      include_context "with the real autoremove logic"

      let(:app) { installed_formula("app", requested: true, runtime: ["foo"]) }

      it "keeps dependencies" do
        another_keg = instance_double(Keg, name: "app", tab: app.any_installed_keg.tab)
        allow(app).to receive(:installed_kegs).and_return([app.any_installed_keg, another_keg])
        installed_formulae(app, installed_formula("foo", poured: true))

        expect { described_class.autoremove(dry_run: true, removed_kegs: [app.any_installed_keg]) }
          .not_to output.to_stdout
      end
    end

    context "with the real autoremove logic when an unneeded formula has several installed versions" do
      include_context "with the real autoremove logic"

      let(:foo) do
        formula("foo", tap: Tap.fetch("first/tools")) do
          T.bind(self, T.class_of(Formula))
          url "foo-10.0"
        end
      end

      before do
        ENV["HOMEBREW_NO_ENV_HINTS"] = "1"
        # Another tap only owns a keg while it still provides the formula.
        write_test_file(Tap.fetch("second/tools").new_formula_path("foo"), "")
        other_tap_keg = HOMEBREW_CELLAR/"foo/9.2"
        alias_keg = HOMEBREW_CELLAR/"foo@1/1.5"
        old_name_keg = HOMEBREW_CELLAR/"old-foo/9.5"
        separate_formula_keg = HOMEBREW_CELLAR/"foo@2/2.0"
        requested = { HOMEBREW_CELLAR/"foo/9.0" => false, HOMEBREW_CELLAR/"foo/9.1" => true, other_tap_keg => false,
                      HOMEBREW_CELLAR/"foo/10.0" => false, HOMEBREW_CELLAR/"foo/11.0" => true,
                      HOMEBREW_CELLAR/"foo/100.0" => nil, alias_keg => false, old_name_keg => false,
                      separate_formula_keg => false }
        requested.each do |prefix, installed_on_request|
          prefix.mkpath
          tap = "first/tools"
          tap = "second/tools" if prefix == other_tap_keg
          (prefix/AbstractTab::FILENAME).write({ installed_on_request:, source: { tap: } }.to_json)
        end
        allow(foo).to receive_messages(aliases: ["foo@1"], oldnames: ["old-foo"])
        installed_formulae(foo)
      end

      after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"second" }

      it "uninstalls only known dependencies from its tap, also under an old name or an alias" do
        abv = Keg.new(HOMEBREW_CELLAR/"foo/9.0").abv
        expect { described_class.autoremove }.to output(<<~EOS).to_stdout
          ==> Autoremoving 1 unneeded formula:
          first/tools/foo
          Uninstalling #{HOMEBREW_CELLAR}/foo@1/1.5... (#{abv})
          Uninstalling #{HOMEBREW_CELLAR}/foo/9.0... (#{abv})
          Uninstalling #{HOMEBREW_CELLAR}/foo/10.0... (#{abv})
          foo 9.1, 9.2, 11.0 and 100.0 are still installed.
          To remove all versions, run:
            brew uninstall --force foo
          Uninstalling #{HOMEBREW_CELLAR}/old-foo/9.5... (#{abv})
        EOS
      end
    end
  end

  describe "::prune_prefix_symlinks_and_directories" do
    def lib = HOMEBREW_PREFIX/"lib"

    before do
      lib.mkpath
    end

    it "keeps required empty directories" do
      cleanup.prune_prefix_symlinks_and_directories
      expect(lib).to exist.and have_attributes(children: be_empty)
    end

    it "removes broken symlinks" do
      FileUtils.ln_s lib/"foo", lib/"bar"
      FileUtils.touch lib/"baz"

      cleanup.prune_prefix_symlinks_and_directories
      expect(lib).to exist.and have_attributes(children: eq([lib/"baz"]))
    end

    it "removes empty directories" do
      dir = lib/"test"
      dir.mkpath
      file = lib/"keep/file"
      file.dirname.mkpath
      FileUtils.touch file

      cleanup.prune_prefix_symlinks_and_directories
      expect([dir, file]).to match([not_to_exist, exist])
    end

    context "when libexec exists" do
      let(:libexec) { HOMEBREW_PREFIX/"libexec" }
      let(:link) { libexec/"container" }

      before do
        libexec.mkpath
      end

      after do
        FileUtils.rm_rf libexec
      end

      it "keeps the empty directory" do
        cleanup.prune_prefix_symlinks_and_directories

        expect(libexec).to be_a_directory
      end

      it "removes broken symlinks without removing libexec" do
        link.make_relative_symlink(HOMEBREW_CELLAR/"container/1.0/libexec")

        cleanup.prune_prefix_symlinks_and_directories

        expect(libexec.children).to be_empty
      end

      it "keeps valid symlinks and user files" do
        plugins = libexec/"container/plugins"
        plugins.mkpath
        (plugins/"custom").write "plugin"
        (plugins/"linked").make_relative_symlink(plugins/"custom")

        cleanup.prune_prefix_symlinks_and_directories

        expect(plugins.children).to contain_exactly(plugins/"custom", plugins/"linked")
      end

      it "reports broken symlinks during a dry run" do
        link.make_relative_symlink(HOMEBREW_CELLAR/"container/1.0/libexec")

        expect do
          described_class.new(dry_run: true).prune_prefix_symlinks_and_directories
        end.to output("Would remove (broken link): #{link}\n").to_stdout
      end

      it "keeps broken symlinks during a dry run" do
        link.make_relative_symlink(HOMEBREW_CELLAR/"container/1.0/libexec")

        described_class.new(dry_run: true).prune_prefix_symlinks_and_directories

        expect(link).to be_a_symlink
      end
    end

    context "when nested directories exist with only broken symlinks" do
      def dir = HOMEBREW_PREFIX/"lib/foo"
      let(:child_dir) { dir/"bar" }
      let(:broken_link) { dir/"broken" }
      let(:link_to_broken_link) { child_dir/"another-broken" }

      def grandchild_dir = child_dir/"baz"

      before do
        grandchild_dir.mkpath
        FileUtils.ln_s dir/"missing", broken_link
        FileUtils.ln_s broken_link, link_to_broken_link
      end

      it "removes broken symlinks and resulting empty directories" do
        cleanup.prune_prefix_symlinks_and_directories
        expect(dir).not_to exist
      end

      it "doesn't remove anything and only prints removal steps if `dry_run` is true", :aggregate_failures do
        expect do
          described_class.new(dry_run: true).prune_prefix_symlinks_and_directories
        end.to output(<<~EOS).to_stdout
          Would remove (broken link): #{link_to_broken_link}
          Would remove (broken link): #{broken_link}
          Would remove (empty directory): #{grandchild_dir}
          Would remove (empty directory): #{child_dir}
          Would remove (empty directory): #{dir}
        EOS

        expect(broken_link).to be_a_symlink
        expect(link_to_broken_link).to be_a_symlink
        expect(grandchild_dir).to exist
      end
    end

    it "removes broken symlinks for uninstalled migrated Casks", :aggregate_failures do
      caskroom = Cask::Caskroom.path
      old_cask_dir = caskroom/"old"
      new_cask_dir = caskroom/"new"
      unrelated_cask_dir = caskroom/"other"
      unrelated_cask_dir.mkpath
      FileUtils.ln_s new_cask_dir, old_cask_dir

      cleanup.prune_prefix_symlinks_and_directories
      expect(unrelated_cask_dir).to exist
      expect(old_cask_dir).not_to be_a_symlink
      expect(old_cask_dir).not_to exist
    end

    it "only reports broken symlinks for uninstalled migrated Casks during a dry run", :aggregate_failures do
      old_cask_dir = Cask::Caskroom.path/"old"
      old_cask_dir.dirname.mkpath
      FileUtils.ln_s Cask::Caskroom.path/"new", old_cask_dir

      expect { described_class.new(dry_run: true).prune_prefix_symlinks_and_directories }
        .to output("Would remove (broken link): #{old_cask_dir}\n").to_stdout
      expect(old_cask_dir).to be_a_symlink
    end

    it "unregisters broken info file symlinks before removing them", :aggregate_failures do
      info_file = HOMEBREW_PREFIX/"share/info/foo.info"
      info_file.dirname.mkpath
      FileUtils.ln_s HOMEBREW_CELLAR/"foo/1.0/share/info/foo.info", info_file

      expect(Utils::Path).to receive(:uninstall_info).with(info_file, verbose: false)
      cleanup.prune_prefix_symlinks_and_directories
      expect(info_file).not_to be_a_symlink
    end
  end

  describe "#cleanup_formula" do
    it "preserves .DS_Store files during a dry run" do
      formula = Testball.new
      metadata = formula.rack/".DS_Store"
      metadata.dirname.mkpath
      metadata.write "metadata"

      described_class.new(dry_run: true).cleanup_formula(formula, quiet: true)

      expect(metadata).to exist
    end

    it "preserves cache database files during a dry run" do
      cache_files = %w[desc_cache.json linkage.db linkage.db.db].map { |name| HOMEBREW_CACHE/name }
      cache_files.each { |path| path.write "cache" }

      described_class.new(dry_run: true).cleanup_formula(Testball.new, quiet: true)

      expect(cache_files).to all(exist)
    end

    it "preserves linkage cache entries during a dry run" do
      formula = Testball.new
      cache_file = HOMEBREW_CACHE/"linkage.json"
      cached_linkage = { (formula.rack/"0.1").to_s => { "keg_files_dylibs" => {} } }
      cache_file.write cached_linkage.to_json

      described_class.new(dry_run: true).cleanup_formula(formula, quiet: true)

      expect(JSON.parse(cache_file.read)).to eq(cached_linkage)
    end
  end

  describe "#cleanup_cache_db" do
    it "removes the linkage cache entries of kegs that are no longer installed" do
      installed_keg = HOMEBREW_CELLAR/"foo/1.0"
      installed_keg.mkpath
      cache_file = HOMEBREW_CACHE/"linkage.json"
      cached_linkage = { "keg_files_dylibs" => {} }
      cache_file.write [installed_keg, HOMEBREW_CELLAR/"foo/0.9"].to_h { |keg| [keg.to_s, cached_linkage] }.to_json

      cleanup.cleanup_cache_db

      expect(JSON.parse(cache_file.read)).to eq({ installed_keg.to_s => cached_linkage })
    end
  end

  describe "#cleanup_empty_api_source_directories" do
    it "removes empty directories at any depth and keeps those with files", :aggregate_failures do
      empty_tap = HOMEBREW_CACHE/"api-source/homebrew/homebrew-core"
      (empty_tap/"abc123/Formula").mkpath
      source = HOMEBREW_CACHE/"api-source/homebrew/homebrew-cask/def456/Cask/foo.rb"
      write_test_file(source, "")

      cleanup.cleanup_empty_api_source_directories

      expect(empty_tap).not_to exist
      expect(source).to exist
    end
  end

  describe "#cleanup_unreferenced_downloads" do
    def downloads = HOMEBREW_CACHE/"downloads"

    before { downloads.mkpath }

    it "removes the files and directories that no cache entry links to" do
      referenced = downloads/"aaa--foo-1.0.tar.gz"
      FileUtils.touch [referenced, downloads/"bbb--bar-1.0.tar.gz"]
      (downloads/"ccc--baz-1.0").mkpath
      (HOMEBREW_CACHE/"foo--1.0.tar.gz").make_symlink(referenced)

      cleanup.cleanup_unreferenced_downloads

      expect(downloads.children).to eq([referenced])
    end

    it "removes incomplete downloads that are not in progress" do
      incomplete = downloads/"aaa--foo-1.0.tar.gz.incomplete"
      FileUtils.touch incomplete

      cleanup.cleanup_unreferenced_downloads

      expect(incomplete).not_to exist
    end

    it "keeps incomplete downloads that are still in progress" do
      incomplete = downloads/"aaa--foo-1.0.tar.gz.incomplete"
      FileUtils.touch incomplete
      download_lock = DownloadLock.new(incomplete)
      download_lock.lock

      cleanup.cleanup_unreferenced_downloads

      expect(incomplete).to exist
    ensure
      download_lock&.unlock
    end
  end

  describe "#cleanup_portable_ruby with the vendored Ruby forced" do
    def vendor_dir = HOMEBREW_LIBRARY/"Homebrew/vendor"
    def current_ruby = vendor_dir/"portable-ruby/9.8.7"
    def outdated_ruby = vendor_dir/"portable-ruby/9.7.6"
    def outdated_gems = vendor_dir/"bundle/ruby/9.7.0"

    before do
      ENV["HOMEBREW_FORCE_VENDOR_RUBY"] = "1"
      (vendor_dir/"portable-ruby-version").write "9.8.7\n"
      [current_ruby, outdated_ruby, outdated_gems, vendor_dir/"bundle/ruby/9.8.0"].each(&:mkpath)
      FileUtils.touch vendor_dir/"bundle/ruby/.homebrew_gem_groups"
    end

    it "removes outdated portable Rubies and cleans their gems with Git", :aggregate_failures do
      expect(Utils).to receive(:popen_read).once
                                           .with("git", "-C", HOMEBREW_REPOSITORY, "clean", "-ffqx", outdated_gems)
                                           .and_return("")

      cleanup.cleanup_portable_ruby

      expect(outdated_ruby).not_to exist
      expect(current_ruby).to exist
    end

    it "only reports what would be removed during a dry run", :aggregate_failures do
      allow(Utils).to receive(:popen_read)
        .with("git", "-C", HOMEBREW_REPOSITORY, "clean", "-nx", outdated_gems)
        .and_return("Would remove #{outdated_gems}\n")

      expect { described_class.new(dry_run: true).cleanup_portable_ruby }.to output(<<~EOS).to_stdout
        Would remove #{outdated_gems}
        Would remove: #{outdated_ruby} (#{outdated_ruby.abv})
      EOS
      expect(outdated_ruby).to exist
    end

    it "keeps the gems of the current portable Ruby when no portable Ruby is outdated" do
      FileUtils.rm_r outdated_ruby

      expect(Utils).not_to receive(:popen_read)

      cleanup.cleanup_portable_ruby
    end
  end

  describe "formula cleanup" do
    let(:formulae) do
      [["1.0", 0], ["0.2", 1], ["0.3", 1], ["0.1", 2]].map do |number, scheme|
        formula = Class.new(Testball) do
          version number
          version_scheme scheme
        end.new
        formula.brew { formula.install }
        Tab.create(formula, DevelopmentTools.default_compiler, :libcxx).write
        formula
      end
    end

    specify "::cleanup_formula", :aggregate_failures do
      expect(formulae).to all(be_latest_version_installed)
      cleanup.cleanup_formula formulae.fetch(2)
      expect(formulae.map(&:latest_version_installed?)).to eq([false, false, true, true])
    end
  end

  describe "#formula_cache_paths" do
    let(:cache) { mktmpdir/"cache" }
    let(:testball) { instance_double(Formula, name: "testball") }

    before do
      cache.mkpath
    end

    it "returns only the formula's own downloads and bottle manifests" do
      matching = [
        cache/"testball--1.0.tar.gz",
        cache/"testball--rsrc--1.0.txt",
        cache/"testball_bottle_manifest--1.0.bottle_manifest.json",
      ]
      non_matching = [
        cache/".testball--1.0.tar.gz",
        cache/"testball-foo--1.0.tar.gz",
        cache/"testball_bottle_manifest",
        cache/"testballs--1.0.tar.gz",
      ]
      (matching + non_matching).each { |path| FileUtils.touch path }

      expect(described_class.new(cache:).formula_cache_paths(testball)).to eq(matching)
    end

    it "reads the cache directory only once for multiple formulae" do
      cleanup = described_class.new(cache:)

      expect(cache).to receive(:children).once.and_return([cache/"testball--1.0.tar.gz"])

      cleanup.formula_cache_paths(testball)
      cleanup.formula_cache_paths(instance_double(Formula, name: "other"))
    end
  end

  describe "#cleanup_temp_staging" do
    it "removes leftover staged cask downloads" do
      staged_path = HOMEBREW_TEMP_CASKROOM/"local-caffeine/1.2.3"
      staged_path.mkpath
      FileUtils.ln_s staged_path, "#{staged_path}.staged"

      cleanup.cleanup_temp_staging

      expect(HOMEBREW_TEMP_CASKROOM/"local-caffeine").not_to exist
    end

    it "warns and continues when a leftover cannot be removed", :aggregate_failures do
      read_only = HOMEBREW_TEMP_CASKROOM/"a-read-only/1.0/App.app/Contents"
      (read_only/"file").dirname.mkpath
      FileUtils.touch read_only/"file"
      read_only.chmod 0555
      removable = HOMEBREW_TEMP_CASKROOM/"b-removable/1.0"
      removable.mkpath

      expect { cleanup.cleanup_temp_staging }.to output(/Permission denied/).to_stderr
      expect(HOMEBREW_TEMP_CASKROOM/"b-removable").not_to exist
    ensure
      read_only&.chmod 0755
    end
  end

  context "for a dry run" do
    let(:cask) do
      Cask::Cask.new("cleanup-dry-run") do
        version "1.0"
        sha256 :no_check
        url "https://example.com/cleanup-dry-run-1.0.zip"
      end
    end

    it "preserves cask .DS_Store files" do
      metadata = cask.caskroom_path/".DS_Store"
      metadata.dirname.mkpath
      metadata.write "metadata"

      described_class.new(dry_run: true).cleanup_cask(cask)

      expect(metadata).to exist
    end
  end

  describe "#cleanup_cask", :cask do
    before do
      Cask::Cache.path.mkpath
    end

    shared_context "when given a versioned cask and its URL basename is another cask's token" do
      let(:cask) { Cask::CaskLoader.load("local-transmission") }

      let(:other_cask) do
        Cask::Cask.new("other-cask") do
          version "1.0"
          url "https://example.com/local-transmission"
        end
      end

      let(:download) { Cask::Cache.path/"#{cask.token}--#{cask.version}.dmg" }

      before { FileUtils.touch download }
    end

    context "when given a versioned cask and its URL basename is another cask's token" do
      include_context "when given a versioned cask and its URL basename is another cask's token"

      it "does not remove the other cask's download" do
        cleanup.cleanup_cask(other_cask)

        expect(download).to exist
      end
    end

    context "when a versioned cask URL basename matches a token in several taps" do
      include_context "when given a versioned cask and its URL basename is another cask's token"

      before do
        ambiguity = Cask::TapCaskAmbiguityError.new(cask.token, [])
        allow(Cask::CaskLoader).to receive(:load_from_name).and_call_original
        allow(Cask::CaskLoader).to receive(:load_from_name).with(cask.token, warn: false).and_raise(ambiguity)
      end

      it "does not remove the download" do
        cleanup.cleanup_cask(other_cask)
        cleanup.cleanup_cask(cask)

        expect(download).to exist
      end
    end

    context "when a versioned cask URL basename matches a token in an untrusted tap" do
      include_context "when given a versioned cask and its URL basename is another cask's token"

      before do
        allow(Cask::CaskLoader).to receive(:load_from_name).and_call_original
        allow(Cask::CaskLoader).to receive(:load_from_name).with(cask.token, warn: false)
                                                           .and_raise(Homebrew::UntrustedTapError, "untrusted tap")
      end

      it "warns and does not remove the download", :aggregate_failures do
        cleanup.cleanup_cask(other_cask)

        expect { cleanup.cleanup_cask(cask) }.to output("Warning: untrusted tap\n").to_stderr
        expect(download).to exist
      end
    end

    shared_context "when given a versioned cask" do
      let(:cask) { Cask::CaskLoader.load("local-transmission") }
    end

    context "when given a versioned cask" do
      include_context "when given a versioned cask"

      it "removes the download if it is not for the latest version" do
        download = Cask::Cache.path/"#{cask.token}--7.8.9"

        FileUtils.touch download

        cleanup.cleanup_cask(cask)

        expect(download).not_to exist
      end

      it "does not remove downloads for the latest version" do
        download = Cask::Cache.path/"#{cask.token}--#{cask.version}"

        FileUtils.touch download

        cleanup.cleanup_cask(cask)

        expect(download).to exist
      end
    end

    context "when given a versioned cask and the latest version ends with a comma" do
      include_context "when given a versioned cask"

      let(:test_cask) do
        version = Cask::DSL::Version.new("7.2,2023.3,")
        instance_double(Cask::Cask,
                        token:             "trailing-comma",
                        version:,
                        installed_version: version,
                        url:               nil,
                        caskroom_path:     Cask::Caskroom.path/"trailing-comma")
      end

      it "does not remove downloads" do
        download = Cask::Cache.path/"#{test_cask.token}--#{test_cask.version}.zip"

        allow(Cask::CaskLoader).to receive(:load_from_name).with(test_cask.token, warn: false).and_return(test_cask)
        FileUtils.touch download

        cleanup.cleanup_cask(test_cask)

        expect(download).to exist
      end
    end

    context "when given a versioned cask and the cask has no version on the current system" do
      include_context "when given a versioned cask"

      let(:test_cask) do
        instance_double(Cask::Cask,
                        token:             "macos-only",
                        version:           nil,
                        installed_version: nil,
                        url:               nil,
                        caskroom_path:     Cask::Caskroom.path/"macos-only")
      end

      it "removes downloads" do
        download = Cask::Cache.path/"#{test_cask.token}--1.0.AppImage"

        allow(Cask::CaskLoader).to receive(:load_from_name).with(test_cask.token, warn: false).and_return(test_cask)
        FileUtils.touch download

        cleanup.cleanup_cask(test_cask)

        expect(download).not_to exist
      end
    end

    context "when given a `:latest` cask" do
      # Not `latest`: that is also the token of a real cask, which is loaded instead when its API data is cached.
      let(:cask) { Cask::CaskLoader.load("version-latest") }

      it "does not remove the download for the latest version" do
        download = Cask::Cache.path/"#{cask.token}--#{cask.version}"

        FileUtils.touch download

        cleanup.cleanup_cask(cask)

        expect(download).to exist
      end

      it "removes the download for the latest version after 30 days" do
        download = Cask::Cache.path/"#{cask.token}--#{cask.version}"
        FileUtils.touch download
        allow(DateTime).to receive(:now).and_return(DateTime.now + 31)

        cleanup.cleanup_cask(cask)

        expect(download).not_to exist
      end
    end
  end

  describe "::cleanup_logs" do
    let(:path) { HOMEBREW_LOGS/"delete_me" }

    before do
      path.mkpath
    end

    it "cleans all logs if prune is 0" do
      described_class.new(days: 0).cleanup_logs
      expect(path).not_to exist
    end

    it "cleans up logs if older than 30 days" do
      allow_any_instance_of(Pathname).to receive(:ctime).and_return((DateTime.now - 31).to_time)
      allow_any_instance_of(Pathname).to receive(:mtime).and_return((DateTime.now - 31).to_time)
      cleanup.cleanup_logs
      expect(path).not_to exist
    end

    it "does not clean up logs less than 30 days old" do
      allow_any_instance_of(Pathname).to receive(:ctime).and_return((DateTime.now - 15).to_time)
      allow_any_instance_of(Pathname).to receive(:mtime).and_return((DateTime.now - 15).to_time)
      cleanup.cleanup_logs
      expect(path).to exist
    end
  end

  describe "::cleanup_bootsnap" do
    it "removes stale keys and keeps the current key" do
      cache = mktmpdir
      current = cache/"bootsnap/current"
      stale = cache/"bootsnap/stale"
      current.mkpath
      stale.mkpath
      allow(Homebrew::Bootsnap).to receive(:key).and_return("current")

      described_class.new(cache:).cleanup_bootsnap

      expect([current.exist?, stale.exist?]).to eq([true, false])
    end
  end

  describe "::cleanup_cache" do
    context "for full cache cleanup" do
      before do
        Cask::Cache.path.mkpath
        FileUtils.touch Cask::Cache.path/"transmission-2.61.dmg--7.8.9.dmg"
        (Cask::Cache.path/"caffeine.zip--latest.zip").make_symlink(Cask::Cache.path/"missing.zip")
      end

      it "prunes old and broken legacy cask downloads", :cask do
        allow(DateTime).to receive(:now).and_return(DateTime.now + cleanup.days + 1)

        cleanup.cleanup_cache

        expect(Cask::Cache.path.children).to be_empty
      end
    end

    it "cleans up incomplete downloads" do
      incomplete = (HOMEBREW_CACHE/"something.incomplete")
      incomplete.mkpath

      cleanup.cleanup_cache

      expect(incomplete).not_to exist
    end

    it "cleans up 'cargo_cache'" do
      cargo_cache = (HOMEBREW_CACHE/"cargo_cache")
      cargo_cache.mkpath

      cleanup.cleanup_cache

      expect(cargo_cache).not_to exist
    end

    it "cleans up 'go_cache'" do
      go_cache = (HOMEBREW_CACHE/"go_cache")
      go_cache.mkpath

      cleanup.cleanup_cache

      expect(go_cache).not_to exist
    end

    it "cleans up 'bundler_cache'" do
      bundler_cache = (HOMEBREW_CACHE/"bundler_cache")
      bundler_cache.mkpath

      cleanup.cleanup_cache

      expect(bundler_cache).not_to exist
    end

    it "prunes only old files from the content-addressed 'npm_cache'" do
      npm_cache = (HOMEBREW_CACHE/"npm_cache")
      old_file = npm_cache/"_cacache/old"
      new_file = npm_cache/"_cacache/new"
      [old_file, new_file].each do |file|
        write_test_file(file, "")
      end
      allow(described_class).to receive(:prune?).and_return(false)
      allow(described_class).to receive(:prune?).with(old_file, anything).and_return(true)

      cleanup.cleanup_cache

      expect([old_file, new_file]).to match([not_to_exist, exist])
    end

    it "only reports the 'npm_cache' files that a dry run would prune", :aggregate_failures do
      npm_cache = HOMEBREW_CACHE/"npm_cache"
      old_file = npm_cache/"_cacache/old"
      write_test_file(old_file, "")

      expect { described_class.new(dry_run: true, scrub: true).cleanup_cache([{ path: npm_cache, type: nil }]) }
        .to output("Would prune 1 file from: #{npm_cache}\n").to_stdout
      expect(old_file).to exist
    end

    it "cleans up 'glide_home'" do
      glide_home = (HOMEBREW_CACHE/"glide_home")
      glide_home.mkpath

      cleanup.cleanup_cache

      expect(glide_home).not_to exist
    end

    it "cleans up 'java_cache'" do
      java_cache = (HOMEBREW_CACHE/"java_cache")
      java_cache.mkpath

      cleanup.cleanup_cache

      expect(java_cache).not_to exist
    end

    it "keeps the content-addressed 'npm_cache'" do
      npm_cache = (HOMEBREW_CACHE/"npm_cache")
      npm_cache.mkpath

      cleanup.cleanup_cache

      expect(npm_cache).to exist
    end

    it "cleans up 'gclient_cache'" do
      gclient_cache = (HOMEBREW_CACHE/"gclient_cache")
      gclient_cache.mkpath

      cleanup.cleanup_cache

      expect(gclient_cache).not_to exist
    end

    it "cleans up all files and directories" do
      git = (HOMEBREW_CACHE/"gist--git")
      gist = (HOMEBREW_CACHE/"gist")
      svn = (HOMEBREW_CACHE/"gist--svn")

      git.mkpath
      gist.mkpath
      FileUtils.touch svn

      described_class.new(days: 0).cleanup_cache

      expect([git, gist, svn]).to match([not_to_exist, exist, not_to_exist])
    end

    it "does not clean up directories that are not VCS checkouts" do
      git = (HOMEBREW_CACHE/"git")
      git.mkpath

      described_class.new(days: 0).cleanup_cache

      expect(git).to exist
    end

    it "cleans up VCS checkout directories with modified time < prune time" do
      foo = (HOMEBREW_CACHE/"--foo")
      foo.mkpath
      allow_any_instance_of(Pathname).to receive(:ctime).and_return(Time.now - (2 * 60 * 60 * 24))
      allow_any_instance_of(Pathname).to receive(:mtime).and_return(Time.now - (2 * 60 * 60 * 24))
      described_class.new(days: 1).cleanup_cache
      expect(foo).not_to exist
    end

    it "does not clean up VCS checkout directories with modified time >= prune time" do
      foo = (HOMEBREW_CACHE/"--foo")
      foo.mkpath
      described_class.new(days: 1).cleanup_cache
      expect(foo).to exist
    end

    context "when pruning internal API files" do
      let(:cache) { mktmpdir/"cache" }

      let(:api_package_files) do
        [
          cache/"api/internal/packages.arm64_golden_gate.jws.json",
          cache/"api/internal/packages.arm64_tahoe.jws.json",
        ]
      end

      before do
        api_package_files.each do |api_package_file|
          api_package_file.dirname.mkpath
          FileUtils.touch api_package_file
        end

        described_class.new(days: 0, cache:).cleanup_cache
      end

      it "keeps internal package API files without scrubbing" do
        expect(api_package_files.map(&:exist?)).to eq([true, true])
      end
    end

    context "when pruning resource API files" do
      let(:cache) { mktmpdir/"cache" }

      let(:api_resource_files) { [cache/"api/cask/foo.json", cache/"api/formula/foo.json"] }

      before do
        api_resource_files.each do |file|
          file.dirname.mkpath
          FileUtils.touch file
        end

        described_class.new(days: 0, cache:).cleanup_cache
      end

      it "cleans up per-resource API files" do
        expect(api_resource_files.map(&:exist?)).to eq([false, false])
      end
    end

    context "with scrub" do
      let(:cache) { mktmpdir/"cache" }

      let(:api_resource_files) { [cache/"api/cask/foo.json", cache/"api/formula/foo.json"] }

      before do
        api_resource_files.each do |file|
          file.dirname.mkpath
          FileUtils.touch file
        end

        described_class.new(scrub: true, cache:).cleanup_cache
      end

      it "cleans up per-resource API files" do
        expect(api_resource_files.map(&:exist?)).to eq([false, false])
      end
    end

    context "with scrubbing enabled" do
      let(:cache) { mktmpdir/"cache" }

      let(:api_internal) { cache/"api/internal" }

      let!(:current_api_package_file) { api_internal/Homebrew::API::Internal.cached_packages_json_file_path.basename }

      let(:stale_api_package_file) { api_internal/"packages.stale.jws.json" }

      it "cleans up non-current internal package API files" do
        api_package_files = [current_api_package_file, stale_api_package_file]
        api_jws_files = [
          cache/"api/formula.jws.json",
          cache/"api/cask.jws.json",
        ]
        (api_package_files + api_jws_files).each { |file| write_test_file(file, "") }

        described_class.new(scrub: true, cache:).cleanup_cache

        expect([*api_package_files, *api_jws_files].map(&:exist?)).to eq([true, false, true, true])
      end
    end

    context "with scrubbing enabled and API payload sidecars" do
      let(:cache) { mktmpdir/"cache" }

      let(:current_basename) { Homebrew::API::Internal.cached_packages_json_file_path.basename }

      let(:kept_files) do
        [
          api_internal/current_basename,
          api_internal/"#{current_basename}.payload",
          api_internal/"#{current_basename}.payload.index",
          api_internal/"#{current_basename}.etag",
          api_internal/"#{current_basename}.etag.url",
        ]
      end

      let(:scrubbed_files) do
        [
          api_internal/"packages.stale.jws.json.payload",
          api_internal/"packages.stale.jws.json.payload.index",
          api_internal/"#{current_basename}.payload.tmp",
        ]
      end

      def api_internal = cache/"api/internal"

      before do
        (kept_files + scrubbed_files).each do |file|
          file.dirname.mkpath
          FileUtils.touch file
        end
        described_class.new(scrub: true, cache:).cleanup_cache
      end

      it "cleans up non-current internal package API payload sidecars" do
        expect((kept_files + scrubbed_files).map(&:exist?)).to eq([true, true, true, true, true, false, false, false])
      end
    end

    context "without cleaning directories" do
      let(:root_file) { HOMEBREW_CACHE/"api-source/Homebrew/homebrew-core/abc123/README.md" }

      let(:nested_file) { HOMEBREW_CACHE/"api-source/Homebrew/homebrew-core/abc123/Formula/a/testball.rb" }

      let(:nested_symlink) { HOMEBREW_CACHE/"api-source/Homebrew/homebrew-core/abc123/patches/subdir/noop-a.diff" }

      let(:nested_directory) { HOMEBREW_CACHE/"api-source/Homebrew/homebrew-core/abc123/patches/keep" }

      before do
        symlink_target = mktmpdir/"noop-a.diff"

        [root_file, nested_file].each { |file| write_test_file(file, "") }
        nested_symlink.dirname.mkpath
        nested_directory.mkpath
        FileUtils.touch symlink_target
        FileUtils.ln_s symlink_target, nested_symlink
      end

      it "cleans up API source files and symlinks at any depth" do
        described_class.new(days: 0).cleanup_cache

        expect([root_file.exist?, nested_file.exist?, nested_symlink.exist?, nested_directory.exist?])
          .to eq([false, false, false, true])
      end
    end

    context "with recent API source local patches" do
      let(:patch_file) { HOMEBREW_CACHE/"api-source/Homebrew/homebrew-core/abc123/patches/noop-a.diff" }

      let(:nested_patch_file) { HOMEBREW_CACHE/"api-source/Homebrew/homebrew-core/abc123/patches/subdir/noop-b.diff" }

      before do
        patch_file.dirname.mkpath
        nested_patch_file.dirname.mkpath
        FileUtils.touch patch_file
      end

      it "does not treat the patches as stale" do
        FileUtils.touch nested_patch_file

        cleanup.cleanup_cache

        expect([patch_file.exist?, nested_patch_file.exist?]).to eq([true, true])
      end
    end

    context "when tap git head matches" do
      let(:source_file) { HOMEBREW_CACHE/"api-source/Homebrew/homebrew-core/abc123/Formula/testball.rb" }

      let(:nested_source_file) { HOMEBREW_CACHE/"api-source/Homebrew/homebrew-core/abc123/Formula/a/testball.rb" }

      let!(:package) { instance_double(Formula, tap_git_head: "abc123") }

      before do
        source_file.dirname.mkpath
        nested_source_file.dirname.mkpath
        FileUtils.touch source_file
        FileUtils.touch nested_source_file
      end

      it "keeps current API formula source paths", :aggregate_failures do
        expect(Formulary).to receive(:factory).with("Homebrew/homebrew-core/testball").twice.and_return(package)

        cleanup.cleanup_cache([{ path: source_file, type: :api_source },
                               { path: nested_source_file, type: :api_source }])

        expect([source_file.exist?, nested_source_file.exist?]).to eq([true, true])
      end
    end

    it "removes cached API cask source paths" do
      source_file = HOMEBREW_CACHE/"api-source/Homebrew/homebrew-cask/abc123/Cask/testball.rb"
      source_file.dirname.mkpath
      FileUtils.touch source_file

      cleanup.cleanup_cache([{ path: source_file, type: :api_source }])

      expect(source_file).not_to exist
    end

    context "with a cached patch that the formula still uses" do
      let(:cached_patch) { HOMEBREW_CACHE/"patchball--patch--#{"a" * 64}.diff" }
      let(:patched_formula) do
        formula("patchball") do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/patchball-1.0.tar.gz"

          patch do
            url "https://brew.sh/patchball.diff"
            sha256 "a" * 64
          end
        end
      end

      it "keeps the patch" do
        allow(Formulary).to receive(:from_rack).with(HOMEBREW_CELLAR/"patchball", from_cache: true)
                                               .and_return(patched_formula)
        FileUtils.touch cached_patch

        cleanup.cleanup_cache([{ path: cached_patch, type: nil }], cleanup_unreferenced: false)

        expect(cached_patch).to exist
      end
    end

    context "with GitHub Actions artifacts" do
      let(:artifact) { HOMEBREW_CACHE/"gh-actions-artifact/bottles.zip" }

      before { write_test_file(artifact, "") }

      it "keeps recent artifacts" do
        cleanup.cleanup_cache

        expect(artifact).to exist
      end

      it "removes artifacts older than three days" do
        allow(DateTime).to receive(:now).and_return(DateTime.now + 4)

        cleanup.cleanup_cache

        expect(artifact).not_to exist
      end
    end

    it "removes cached API formula source paths whose formula is no longer available" do
      source = HOMEBREW_CACHE/"api-source/thirdparty/homebrew-foo/abc123/Formula/missing.rb"
      write_test_file(source, "")
      allow(Formulary).to receive(:factory).with("thirdparty/homebrew-foo/missing")
                                           .and_raise(FormulaUnavailableError.new("missing"))

      cleanup.cleanup_cache([{ path: source, type: :api_source }])

      expect(source).not_to exist
    end

    context "with downloads for a formula that is not installed" do
      let(:staleball) do
        formula("staleball") do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/staleball-1.0.tar.gz"

          resource "rsrc" do
            url "https://brew.sh/rsrc-2.0.txt"
            sha256 "b" * 64
          end

          patch do
            url "https://brew.sh/staleball.diff"
            sha256 "a" * 64
          end
        end
      end

      before do
        allow(Formulary).to receive(:from_rack).with(HOMEBREW_CELLAR/"staleball", from_cache: true)
                                               .and_return(staleball)
      end

      def cleaned_cache_file(name, scrub: false)
        cache_file = HOMEBREW_CACHE/name
        FileUtils.touch cache_file
        described_class.new(scrub:).cleanup_cache([{ path: cache_file, type: nil }], cleanup_unreferenced: false)
        cache_file
      end

      it "keeps the downloads that the formula still uses", :aggregate_failures do
        expect(cleaned_cache_file("staleball--1.0.tar.gz")).to exist
        expect(cleaned_cache_file("staleball--rsrc--2.0.txt")).to exist
      end

      it "removes the downloads of resources and patches that the formula no longer uses", :aggregate_failures do
        expect(cleaned_cache_file("staleball--rsrc--1.0.txt")).not_to exist
        expect(cleaned_cache_file("staleball--patch--#{"c" * 64}.diff")).not_to exist
      end

      it "removes the formula's current download when scrubbing" do
        expect(cleaned_cache_file("staleball--1.0.tar.gz", scrub: true)).not_to exist
      end
    end

    context "when cleaning old files in HOMEBREW_CACHE" do
      let(:bottle) { HOMEBREW_CACHE/"testball--0.0.1.tag.bottle.tar.gz" }
      let(:testball) { HOMEBREW_CACHE/"testball--0.0.1" }
      let(:testball_resource) { HOMEBREW_CACHE/"testball--rsrc--0.0.1.txt" }

      before do
        FileUtils.touch bottle
        FileUtils.touch testball
        FileUtils.touch testball_resource
        (HOMEBREW_CELLAR/"testball"/"0.0.1").mkpath
        # Create the latest version of testball so the older version is eligible for cleanup.
        (HOMEBREW_CELLAR/"testball"/"0.1/bin").mkpath
        FileUtils.touch(CoreTap.instance.new_formula_path("testball"))
      end

      it "cleans up file if outdated" do
        allow(Utils::Bottles).to receive(:file_outdated?).with(any_args).and_return(true)
        cleanup.cleanup_cache
        expect([bottle, testball, testball_resource]).to all(not_to_exist)
      end

      it "cleans up file if `scrub` is true and formula not installed" do
        described_class.new(scrub: true).cleanup_cache
        expect([bottle, testball, testball_resource]).to all(not_to_exist)
      end

      it "cleans up file if stale" do
        cleanup.cleanup_cache
        expect([bottle, testball, testball_resource]).to all(not_to_exist)
      end
    end

    context "when the cache path is a bottle manifest file" do
      let(:bottle_manifest_path) { HOMEBREW_CACHE/"testball_bottle_manifest--1.0.bottle_manifest.json" }

      before do
        HOMEBREW_CACHE.mkpath
        FileUtils.touch bottle_manifest_path
        (HOMEBREW_CELLAR/"testball"/"0.1/bin").mkpath
        FileUtils.touch(CoreTap.instance.new_formula_path("testball"))
      end

      # Gives the `testball` that its rack loads a bottle of the given version.
      def stub_testball(bottle_version:, **stubs)
        allow(Formulary).to receive(:from_rack).with(HOMEBREW_CELLAR/"testball_bottle_manifest", from_cache: true)
                                               .and_return(nil)
        allow(Formulary).to receive(:from_rack).and_call_original
        allow(Formulary).to receive(:from_rack).with(HOMEBREW_CELLAR/"testball", from_cache: true)
                                               .and_wrap_original do |m, *args, **kwargs|
          formula = m.call(*args, **kwargs)
          if formula
            bottle = instance_double(Bottle, resource: instance_double(Resource, version: bottle_version), rebuild: 1)
            allow(formula).to receive_messages(bottle:, **stubs)
          end
          formula
        end
      end

      # The manifest an index lists is also named for its bottle's tag.
      def cached_manifests
        %w[arm64_big_sur--1.0-1 1.0 arm64_big_sur--2.0-1].map do |label|
          (HOMEBREW_CACHE/"testball_bottle_manifest--#{label}").tap { |path| FileUtils.touch path }
        end
      end

      it "does not remove the file when bottle resource version is nil" do
        stub_testball(bottle_version: nil)
        cleanup.cleanup_cache([{ path: bottle_manifest_path, type: nil }])
        expect(bottle_manifest_path).to exist
      end

      it "removes only the files whose path version differs from bottle version_rebuild" do
        manifests = cached_manifests
        stub_testball(bottle_version: Version.new("1.0"))
        cleanup.cleanup_cache(manifests.map { |path| { path:, type: nil } })
        expect(manifests.select(&:exist?)).to eq(manifests.first(1))
      end

      it "keeps a manifest newer than the formula until the latest version is installed, like the bottle" do
        manifests = cached_manifests
        stub_testball(bottle_version: Version.new("1.0"), latest_version_installed?: false)
        cleanup.cleanup_cache(manifests.map { |path| { path:, type: nil } })
        expect(manifests.select(&:exist?)).to eq(manifests.values_at(0, 2))
      end

      it "removes every manifest with `scrub` when the latest version is not installed, like the bottle" do
        manifests = cached_manifests
        stub_testball(bottle_version: Version.new("1.0"), latest_version_installed?: false)
        described_class.new(scrub: true).cleanup_cache(manifests.map { |path| { path:, type: nil } })
        expect(manifests).to all(not_to_exist)
      end
    end
  end

  describe "::cleanup_cache with cask cache names", :cask, :trust_store do
    before do
      Cask::Cache.path.mkpath
    end

    test_each([false, true]) do |dry_run|
      context "with untrusted casks and dry_run=#{dry_run}" do
        let(:download) { Cask::Cache.path/"untrusted-cask--1.0.zip" }

        before do
          ENV["HOMEBREW_REQUIRE_TAP_TRUST"] = "1"
          tap = Tap.fetch("thirdparty", "foo")
          tap.cask_dir.mkpath
          (tap.cask_dir/"untrusted-cask.rb").write 'raise "untrusted cask evaluated"'
        end

        after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"thirdparty" }

        it "preserves downloads" do
          FileUtils.touch download

          described_class.new(dry_run:).cleanup_cache

          expect(download).to exist
        end
      end

      it "does not evaluate cask source in cache names with dry_run=#{dry_run}" do
        [
          'cask "cache-name" do HOMEBREW_CACHE.join("evaluated").write("yes") end',
          "cask('cache-name') { HOMEBREW_CACHE.join('evaluated').write('yes') }",
          ' cask "cache-name" do; HOMEBREW_CACHE.join("evaluated").write("yes"); end ',
        ].each { |name| FileUtils.touch Cask::Cache.path/"#{name}--1.0.zip" }

        described_class.new(dry_run:).cleanup_cache

        expect(HOMEBREW_CACHE/"evaluated").not_to exist
      end

      it "does not load a relative Ruby file named by a cache entry with dry_run=#{dry_run}" do
        source = mktmpdir/"cache-name.rb"
        source.write 'cask "cache-name" do HOMEBREW_CACHE.join("evaluated").write("yes") end'
        FileUtils.touch Cask::Cache.path/"#{source.basename}--1.0.zip"

        source.dirname.cd { described_class.new(dry_run:).cleanup_cache }

        expect(HOMEBREW_CACHE/"evaluated").not_to exist
      end

      context "with current and outdated downloads and dry_run=#{dry_run}" do
        let(:cask) { Cask::CaskLoader.load("local-transmission") }

        it "removes only outdated downloads" do
          current = Cask::Cache.path/"#{cask.token}--#{cask.version}.dmg"
          outdated = Cask::Cache.path/"#{cask.token}--0.0.dmg"
          [current, outdated].each { |path| FileUtils.touch path }

          described_class.new(dry_run:).cleanup_cache

          expect([current.exist?, outdated.exist?]).to eq([true, dry_run])
        end
      end
    end

    context "when another cask's URL ends in an unavailable cask's token" do
      let(:download) { Cask::Cache.path/"removed-cask--1.0.zip" }

      before do
        cask = Cask::Cask.new("other-cask") do
          version "2.0"
          url "https://example.com/removed-cask"
        end
        allow(Cask::Caskroom).to receive(:casks).and_return([cask])
        download
        payload = HOMEBREW_CACHE/"downloads/removed-cask.zip"
        payload.dirname.mkpath
        FileUtils.touch payload
        download.make_symlink(payload)
      end

      it "preserves the unavailable cask's downloads" do
        cleanup.cleanup_cache

        expect(download).to exist
      end
    end
  end

  describe "::cleanup_cache with formula cache names", :no_api, :trust_store do
    def cleanup_cache_file(cache_file, dry_run:)
      described_class.new(dry_run:).cleanup_cache([{ path: cache_file, type: nil }], cleanup_unreferenced: false)
    end

    test_each([false, true].product(%w[
      untrusted--1.0.tar.gz
      untrusted_bottle_manifest--1.0.bottle_manifest.json
      api-source/thirdparty/homebrew-foo/abc123/Formula/untrusted.rb
    ])) do |(dry_run, name)|
      context "with an untrusted formula cache #{name} and dry_run=#{dry_run}" do
        let(:cache_file) { HOMEBREW_CACHE/name.to_s }

        before do
          ENV["HOMEBREW_REQUIRE_TAP_TRUST"] = "1"
          tap = Tap.fetch("thirdparty", "foo")
          tap.formula_dir.mkpath
          (tap.formula_dir/"untrusted.rb").write 'raise "untrusted formula evaluated"'
          (HOMEBREW_CELLAR/"untrusted/1.0").mkpath

          cache_file.dirname.mkpath
        end

        after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"thirdparty" }

        it "preserves the cache" do
          FileUtils.touch cache_file

          described_class.new(dry_run:).cleanup_cache

          expect(cache_file).to exist
        end
      end
    end

    test_each([false, true].product(%w[
      ..--1.0.tar.gz .--1.0.tar.gz
      .._bottle_manifest--1.0.bottle_manifest.json ._bottle_manifest--1.0.bottle_manifest.json
    ])) do |(dry_run, name)|
      it "keeps #{name} with dry_run=#{dry_run}" do
        cache_file = HOMEBREW_CACHE/name
        (HOMEBREW_CELLAR/"invalid-dot-rack").mkpath
        FileUtils.touch cache_file

        expect { cleanup_cache_file(cache_file, dry_run:) }.not_to change(cache_file, :exist?)
      end
    end

    test_each([false, true]) do |dry_run|
      context "with a local bottle and dry_run=#{dry_run}" do
        let!(:fixture_dir) { mktmpdir }

        let(:bottle_name) { "cache_name.arm64_sonoma.bottle.tar.gz" }

        it "does not load the bottle from a cache name" do
          FileUtils.touch fixture_dir/bottle_name
          cache_file = HOMEBREW_CACHE/"#{bottle_name}--1.0.tar.gz"
          FileUtils.touch cache_file

          expect(Formulary::FromBottleLoader).not_to receive(:try_new)
          Dir.chdir(fixture_dir) { cleanup_cache_file(cache_file, dry_run:) }
        end
      end
    end

    context "when a local formula has the cache name" do
      let(:fixture_dir) { mktmpdir }
      let(:marker) { fixture_dir/"evaluated" }

      before do
        (fixture_dir/"cache-name.rb").write <<~RUBY
          File.write(#{marker.to_s.inspect}, "evaluated")
          class CacheName < Formula
            url "https://example.com/cache-name-1.0.tar.gz"
            sha256 "#{"0" * 64}"
          end
        RUBY
      end

      test_each([false, true]) do |dry_run|
        it "does not evaluate a local formula with dry_run=#{dry_run}" do
          cache_file = HOMEBREW_CACHE/"cache-name.rb--1.0.tar.gz"
          FileUtils.touch cache_file

          Dir.chdir(fixture_dir) do
            expect { cleanup_cache_file(cache_file, dry_run:) }.not_to change(marker, :exist?)
          end
        end

        it "does not evaluate a local formula through a bottle manifest with dry_run=#{dry_run}" do
          cache_file = HOMEBREW_CACHE/"cache-name.rb_bottle_manifest--1.0.bottle_manifest.json"
          FileUtils.touch cache_file

          Dir.chdir(fixture_dir) do
            expect { cleanup_cache_file(cache_file, dry_run:) }.not_to change(marker, :exist?)
          end
        end

        it "does not evaluate a local formula through an installed keg with dry_run=#{dry_run}" do
          (HOMEBREW_CELLAR/"cache-name.rb/1.0").mkpath
          cache_file = HOMEBREW_CACHE/"cache-name.rb--1.0.tar.gz"
          FileUtils.touch cache_file

          Dir.chdir(fixture_dir) do
            expect { cleanup_cache_file(cache_file, dry_run:) }.not_to change(marker, :exist?)
          end
        end
      end
    end
  end

  describe "::cleanup_python_site_packages" do
    context "when cleaning up Python modules" do
      let(:foo_module) { HOMEBREW_PREFIX/"lib/python3.99/site-packages/foo" }
      let(:foo_pycache) { foo_module/"__pycache__" }
      let(:foo_pyc) { foo_pycache/"foo.cypthon-399.pyc" }

      before do
        foo_pycache.mkpath
        FileUtils.touch foo_pyc
      end

      it "cleans up stray `*.pyc` files" do
        cleanup.cleanup_python_site_packages
        expect(foo_pyc).not_to exist
      end

      it "retains `*.pyc` files of installed modules" do
        FileUtils.touch foo_module/"__init__.py"

        cleanup.cleanup_python_site_packages
        expect(foo_pyc).to exist
      end
    end

    it "cleans up stale `*.pyc` files in the top-level `__pycache__`" do
      pycache = HOMEBREW_PREFIX/"lib/python3.99/site-packages/__pycache__"
      foo_pyc = pycache/"foo.cypthon-3.99.pyc"
      pycache.mkpath
      FileUtils.touch foo_pyc

      allow_any_instance_of(Pathname).to receive(:ctime).and_return(Time.now - (2 * 60 * 60 * 24))
      allow_any_instance_of(Pathname).to receive(:mtime).and_return(Time.now - (2 * 60 * 60 * 24))
      described_class.new(days: 1).cleanup_python_site_packages
      expect(foo_pyc).not_to exist
    end
  end
end
