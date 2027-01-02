# typed: true
# frozen_string_literal: true

require "sandbox"
require "unpack_strategy"
require "patch"
require "formula_installer"
require "test/support/fixtures/testball_bottle"

RSpec.describe Sandbox do
  let!(:directory) { mktmpdir }

  let(:sandbox) { described_class.new }
  let(:archive) { TEST_FIXTURE_DIR/"cask/container.tar.gz" }

  before do
    brew_file = mktmpdir/"brew"
    brew_file.write("")
    brew_file.chmod(0400)
    ENV["HOMEBREW_BREW_FILE"] = brew_file.to_s
    allow(described_class).to receive_messages(new: sandbox, isolate_operation?: true)
    allow(sandbox).to receive(:sandbox_command) { |args, _tmpdir| args }
    allow(sandbox).to receive(:apply_before_exec?).and_return(false)
  end

  describe "archive extraction" do
    before do
      temporary_directory = mktmpdir
      HOMEBREW_TEMP.chmod(0555)

      UnpackStrategy::Tar.new(archive, temporary_directory:).extract(to: directory)
    end

    after { HOMEBREW_TEMP.chmod(0755) }

    it "uses a separate process with its own temporary directory" do
      expect(directory/"container").to be_a_file
    end
  end

  it "extracts archives without loading Formula", :every_os do
    check = mktmpdir/"check.rb"
    check.write <<~RUBY
      at_exit { abort "Formula was loaded" if $LOADED_FEATURES.include?("#{HOMEBREW_LIBRARY_PATH}/formula.rb") }
    RUBY
    allow(sandbox).to receive(:sandbox_command) { |args, _| args.insert(1, "-r#{check}") }

    expect { UnpackStrategy::Tar.new(archive).extract(to: directory) }.not_to raise_error
  end

  context "with a copy of the archive" do
    let(:source) { mktmpdir/"archive.tar.gz" }

    before do
      FileUtils.cp archive, source

      strategy = UnpackStrategy::Tar.new(source)
      allow(described_class).to receive(:disclaims_tcc_responsibility?).and_return(true)
      allow(strategy.path).to receive(:stat).and_return(instance_double(File::Stat, dev: HOMEBREW_TEMP.stat.dev + 1))
      allow(sandbox).to receive(:capture).and_wrap_original do |original, *args, **kwargs|
        source.rename("#{source}.unavailable")
        begin
          original.call(*args, **kwargs)
        ensure
          File.rename("#{source}.unavailable", source)
        end
      end

      strategy.extract(to: directory)
    end

    it "extracts archives on another macOS volume without reopening the source in the worker" do
      expect(directory/"container").to be_a_file
    end
  end

  context "with multiple ZIP files" do
    let!(:temporary_directory) { mktmpdir }

    before do
      source = mktmpdir
      FileUtils.cp TEST_FIXTURE_DIR/"cask/caffeine.zip", source/"x.incomplete"
      FileUtils.cp TEST_FIXTURE_DIR/"cask/MyFancyApp.zip", source/"x[!?]incomplete"
      HOMEBREW_TEMP.chmod(0555)

      UnpackStrategy::Zip.new(source/"x[!?]incomplete", merge_xattrs:        true,
                                                        temporary_directory:).extract(to: directory)
    end

    after { HOMEBREW_TEMP.chmod(0755) }

    it "extracts only the selected ZIP in a worker's private temporary directory", :needs_unzip do
      expect([directory.children(false).map(&:to_s), temporary_directory.children]).to eq([["MyFancyApp"], []])
    end
  end

  context "with nested disk images" do
    before do
      mount = UnpackStrategy::Dmg::Mount.new(mktmpdir)
      (mount.path/"container").mkpath
      (mount.path/"container/file").write("contents")
      (mount.path/"Applications").make_symlink("/Applications")
      image = UnpackStrategy::Dmg.new(TEST_FIXTURE_DIR/"cask/container.dmg")
      allow(image).to receive(:mount).and_yield([mount])
      allow(UnpackStrategy::Dmg).to receive(:new).and_return(image)
      archive = mktmpdir/"nested.tar"
      system "tar", "-cf", archive.to_s, "-C", (TEST_FIXTURE_DIR/"cask").to_s, "container.dmg"

      UnpackStrategy::Tar.new(archive).extract_nestedly(to: directory, prioritize_extension: true)
    end

    it "mounts images in the parent and copies their contents in a worker", :needs_mac_tools, :needs_macos do
      expect((directory/"container/file").read).to eq("contents")
    end
  end

  context "with a lone symlink" do
    before do
      source = mktmpdir
      target = mktmpdir/"target"
      target.write("outside")
      (source/"link").make_symlink(target)

      UnpackStrategy::Directory.new(source).extract_nestedly(to: directory)
    end

    it "preserves the link without extracting its target" do
      expect(directory/"link").to be_a_symlink
    end
  end

  context "when a symlink replaces an extraction directory" do
    let!(:strategy) { UnpackStrategy::Tar.new(archive) }

    before do
      outside = mktmpdir
      (outside/"first").write("")
      (outside/"second").write("")
      allow(strategy).to receive(:extract) do |to:, **|
        to.rmdir
        to.make_symlink(outside)
      end
    end

    it "rejects the symlink before granting access" do
      expect { strategy.extract_nestedly(to: mktmpdir) }.to raise_error(/Extraction directory is a symlink/)
    end
  end

  it "unpacks a bottle in one worker" do
    bottle = TestballBottle.new.bottle || raise("Missing bottle")
    bottle.fetch
    expect(sandbox).to receive(:capture).once.and_call_original

    directory.cd { bottle.stage }
  ensure
    bottle&.clear_cache
  end

  it "isolates patch validation" do
    (directory/"file").write("before\n")
    expect(sandbox).to receive(:capture).and_call_original

    Patch.ensure_targets_within!("--- file\n+++ file\n@@ -1 +1 @@\n-before\n+after\n", strip: :p0, base: directory)
  end

  context "with a symlinked patch directory" do
    before do
      outside = mktmpdir
      (outside/"file").write("before\n")
      (directory/"subdir").make_symlink(outside)
    end

    it "rejects the symlink before granting write access" do
      patch = StringPatch.new(:p0, "--- file\n+++ file\n@@ -1 +1 @@\n-before\n+after\n")
      patch.directory = "subdir"

      expect { directory.cd { patch.apply } }.to raise_error(/Patch directory escapes the staged source tree/)
    end
  end

  it "isolates local VCS repository inspection" do
    strategy = GitDownloadStrategy.new("https://example.com/repo.git", "repo", Version.new("1"))
    expect(sandbox).to receive(:capture).and_call_original

    strategy.ref?
  end

  it "keeps local VCS inspection offline" do
    strategy = GitDownloadStrategy.new("https://example.com/repo.git", "repo", Version.new("1"))
    strategy.ref?

    expect(sandbox.profile.rules).to include(have_attributes(allow: false, operation: "network*", filter: nil))
  end

  it "rejects a VCS download symlink before granting write access" do
    strategy = GitDownloadStrategy.new("https://example.com/repo.git", "repo", Version.new("1"))
    strategy.cached_location.make_symlink(mktmpdir)

    expect { strategy.ref? }.to raise_error(/VCS download path is a symlink/)
  end

  context "with an installed formula" do
    let(:test_formula) { formula("sandbox-test", url: "foo-1.0") }

    def link = test_formula.bin/"link"

    before do
      test_formula.bin.mkpath
      (test_formula.prefix/"target").write("@@HOMEBREW_PREFIX@@/bin\n")
      link.make_symlink(test_formula.prefix/"target")
    end

    it "isolates bottle relocation with read-only Bootsnap" do
      expect(sandbox).to receive(:capture)
        .with(anything, hash_including(env: { "HOMEBREW_BOOTSNAP_READONLY" => "1" }))
        .and_call_original

      Keg.new(test_formula.prefix).replace_placeholders_with_locations([Pathname("target")], skip_linkage: true)
    end

    it "repairs install linkage in the sandbox without failing the installation" do
      FormulaInstaller.new(test_formula).fix_dynamic_linkage(Keg.new(test_formula.prefix))

      expect([link.readlink.to_s, Homebrew.failed?]).to eq(["../target", false])
    end

    context "when pouring a bottle" do
      let(:installer) { FormulaInstaller.new(test_formula, ignore_deps: true, quiet: true) }

      before do
        downloader = instance_double(AbstractDownloadStrategy, basename: "sandbox-test", stage: nil)
        allow(installer).to receive_messages(downloadable: instance_double(Resource, downloader:), pour_bottle?: true)
        allow(test_formula.bottle_specification).to receive(:tag_to_cellar).and_return(HOMEBREW_CELLAR.to_s)
      end

      def write_bottle_tab(built_prefix: HOMEBREW_PREFIX.to_s)
        Tab.new(tabfile: test_formula.prefix/AbstractTab::FILENAME, source: { "versions" => {} },
                built_prefix:, changed_files: ["target"]).write
      end

      it "relocates the bottle and repairs its linkage in one worker", :aggregate_failures do
        write_bottle_tab
        expect(sandbox).to receive(:capture).once.and_call_original
        installer.install
        installer.finish

        expect([link.readlink.to_s, link.read]).to eq(["../target", "#{HOMEBREW_PREFIX}/bin\n"])
      end

      it "reports a linkage failure without a backtrace or aborting the pour" do
        write_bottle_tab
        test_formula.bin.chmod(0555)
        expect { installer.pour }.to output(/Failed.*linkage/).to_stderr.and not_to_output(/\.rb:\d+/).to_stdout
      ensure
        test_formula.bin.chmod(0755)
      end

      test_each(%w[ASCII-8BIT UTF-8]) do |encoding|
        it "reports #{encoding} linkage errors containing invalid UTF-8 without aborting the pour" do
          write_bottle_tab
          failure = directory/"failure.rb"
          failure.write <<~RUBY
            require "global"
            require "keg"
            Keg.prepend(Module.new do
              def fix_dynamic_linkage = raise "café\\xFF".b.force_encoding("#{encoding}")
            end)
          RUBY
          allow(sandbox).to receive(:sandbox_command) { |args, _| args.insert(1, "-r#{failure}") }

          expect { installer.pour }.to output(/Failed.*linkage/).to_stderr.and output(/café\uFFFD/).to_stdout
        end
      end

      it "defers linkage repair until after prefix relocation", :aggregate_failures do
        write_bottle_tab(built_prefix: "#{HOMEBREW_PREFIX}-longer")
        installer.install
        expect(link.readlink).to eq(test_formula.prefix/"target")
        installer.finish
        expect(link.readlink.to_s).to eq("../target")
      end
    end
  end

  describe "sandbox_operation.rb", :integration_test do
    let(:worker_temp) { mktmpdir }

    # Runs the worker as `Sandbox#capture` does, with its own temporary
    # directory and the inherited descriptor, but without a sandbox around it.
    def run_operation(action, payload, env: {})
      stdout, stderr, status = ruby_script(
        TEST_FIXTURE_DIR/"scripts/sandbox_worker.rb", (HOMEBREW_LIBRARY_PATH/"sandbox_operation.rb").to_s, action,
        env:   {
          "HOMEBREW_TEMP"        => worker_temp.to_s,
          "HOMEBREW_TEST_TMPDIR" => TEST_TMPDIR,
          # A worker trusts the inherited descriptor only when it cannot write to `brew`.
          "HOMEBREW_BREW_FILE"   => ENV.fetch("HOMEBREW_BREW_FILE"),
          **env,
        },
        stdin: JSON.generate(payload)
      )
      [stdout, stderr, status.success?]
    end

    def extraction(strategy, path, **payload)
      { strategy:, path: path.to_s, to: directory.to_s, basename: path.basename.to_s, verbose: false,
        ref_type: nil, ref: nil, merge_xattrs: false, move: false, **payload }
    end

    it "extracts archives" do
      stdout, _, success = run_operation("extract", extraction("UnpackStrategy::Tar", archive))

      expect([stdout, success, (directory/"container").file?]).to eq(["null", true, true])
    end

    it "opens a private copy of Fossil repositories at the requested ref" do
      repository = mktmpdir/"repository"
      repository.write("fossil repository")
      fossil = mktmpdir/"fossil"
      fossil.write("#!/bin/sh\necho \"$@\" >arguments\n")
      fossil.chmod(0755)

      run_operation("extract", extraction("UnpackStrategy::Fossil", repository, ref_type: "tag", ref: "v1"),
                    env: { "PATH" => "#{fossil.dirname}#{File::PATH_SEPARATOR}#{ENV.fetch("PATH")}" })

      expect([(directory/"arguments").read, (worker_temp/"repository.fossil").read])
        .to eq(["open #{worker_temp}/repository.fossil v1\n", "fossil repository"])
    end

    it "moves the contents of directories" do
      source = mktmpdir
      (source/"file").write("contents")

      run_operation("extract", extraction("UnpackStrategy::Directory", source, move: true))

      expect([(directory/"file").read, source.children]).to eq(["contents", []])
    end

    it "rejects unknown operations" do
      stdout, stderr, success = run_operation("unknown", {})

      expect([stdout, success, stderr]).to match(["", false, /Unknown sandbox operation: unknown \(ArgumentError\)/])
    end

    context "with a keg" do
      let(:keg_path) { HOMEBREW_CELLAR/"sandbox-worker/1.0" }

      def link = keg_path/"bin/link"

      before do
        (keg_path/"bin").mkpath
        (keg_path/"target").write("@@HOMEBREW_PREFIX@@/bin\n")
        link.make_symlink(keg_path/"target")
      end

      def relocation
        { path: keg_path.to_s, files: ["target"], skip_linkage: true, linkage_files: ["target"], fix_linkage: true }
      end

      it "relocates placeholders and repairs linkage" do
        stdout, = run_operation("relocate", relocation)

        expect([JSON.parse(stdout), (keg_path/"target").read, link.readlink.to_s])
          .to eq([{ "require_relocation" => false, "linkage_error" => nil }, "#{HOMEBREW_PREFIX}/bin\n", "../target"])
      end

      it "reports a linkage repair failure without failing the relocation" do
        (keg_path/"bin").chmod(0555)
        stdout, _, success = run_operation("relocate", relocation)

        expect([JSON.parse(stdout), success, (keg_path/"target").read]).to match(
          [{ "require_relocation" => false, "linkage_error" => /#{Regexp.escape(link.to_s)}/ }, true,
           "#{HOMEBREW_PREFIX}/bin\n"],
        )
      ensure
        (keg_path/"bin").chmod(0755)
      end

      it "repairs linkage on its own" do
        stdout, = run_operation("fix_linkage", { path: keg_path.to_s })

        expect([stdout, link.readlink.to_s]).to eq(["false", "../target"])
      end

      it "lists no files as patched when only text files contain the build prefix" do
        (keg_path/"script").write("#!/bin/sh\necho /build/prefix\n")
        stdout, = run_operation("relocate_prefix", { path: keg_path.to_s, keg: keg_path.to_s,
                                                     old_prefix: "/build/prefix", new_prefix: "/new/prefix",
                                                     files: nil })

        expect([stdout, (keg_path/"script").read]).to eq(["[]", "#!/bin/sh\necho /build/prefix\n"])
      end
    end
  end
end
