# typed: true
# frozen_string_literal: true

require "formula"
require "formula_installer"
require "install"
require "keg"
require "sandbox"
require "tab"
require "trust"
require "cmd/install"
require "test/support/fixtures/testball"
require "test/support/fixtures/testball_bottle"
require "test/support/fixtures/testball_fetch"
require "test/support/fixtures/failball"
require "test/support/fixtures/failball_offline_install"

RSpec.describe FormulaInstaller do
  matcher :be_poured_from_bottle do
    match(&:poured_from_bottle)
  end

  def temporary_install(formula, **options)
    expect(formula).not_to be_latest_version_installed

    installer = FormulaInstaller.new(formula, **options)

    with_env(HOMEBREW_NO_INSTALL_FROM_API: "1") do
      installer.fetch
      installer.install
    end

    keg = Keg.new(formula.prefix)

    expect(formula).to be_latest_version_installed

    begin
      Tab.clear_cache
      expect(keg.tab).not_to be_poured_from_bottle

      yield formula if block_given?
    ensure
      Tab.clear_cache
      keg.unlink
      keg.uninstall
      formula.clear_cache
      # there will be log files when sandbox is enable.
      FileUtils.rm_r(formula.logs) if formula.logs.directory?
    end

    expect(keg).not_to exist
    expect(formula).not_to be_latest_version_installed
  end

  it "stores installed JSON when building a stable core formula", :aggregate_failures do
    f = Testball.new(tap: CoreTap.instance)
    installer = described_class.new(f)
    f.prefix.mkpath
    Tab.create(f).write
    allow(installer).to receive(:lock)
    allow(installer).to receive(:build)
    allow(installer).to receive(:clean)

    installer.install
    expect(f.prefix/".brew/testball.rb").not_to exist
    expect(Formulary.from_keg(Keg.new(f.prefix)).path).to eq(f.prefix/".brew/testball.json")
  end

  context "with a basic installation", :uses_sandbox do
    it "installs the executables and formula in the keg", :aggregate_failures do
      temporary_install(Testball.new) do |f|
        expect([f.bin, f.libexec]).to all(be_a_directory)
        expect([f.bin.children.count, f.libexec.children.count]).to eq([3, 1])
        expect(f.prefix/".brew/testball.rb").to be_readable
      end
    end

    it "omits the empty readme, source and licence", :aggregate_failures do
      temporary_install(Testball.new) do |f|
        expect(f.prefix/"readme").not_to exist
        expect(f.prefix/"main.c").not_to exist
        expect(f.prefix/"license").not_to exist
      end
    end

    it "links the binaries in the prefix", :aggregate_failures do
      temporary_install(Testball.new) do |f|
        Keg.new(f.prefix).link
        expect(HOMEBREW_PREFIX/"bin").to be_a_directory
        expect((HOMEBREW_PREFIX/"bin").children.count).to eq(3)
      end
    end
  end

  test_each(%w[macos linux]) do |platform|
    specify "offline installation on #{platform}", needs_linux: platform == "linux",
                                                   needs_macos: platform == "macos" do
      skip "Nested sandboxing is not supported." if Sandbox.nested_sandbox?
      skip "Sandbox not in use." unless Sandbox.use_for?("testing offline installation", warn_without_sandbox: false)

      expect { temporary_install(FailballOfflineInstall.new) }.to raise_error(BuildError)
    end
  end

  context "with an empty lock list" do
    let(:locked) { [] }

    let(:first_formula) { formula("first-failure", url: "foo-1.0") }

    let(:second_formula) { formula("second-failure", url: "foo-1.0") }

    let(:first_installer) { described_class.new(first_formula, ignore_deps: true) }

    let(:second_installer) { described_class.new(second_formula, ignore_deps: true) }

    before do
      allow(described_class).to receive(:locked).and_return(locked)

      [first_installer, second_installer].each do |installer|
        allow(installer).to receive_messages(pour_bottle?: true, quiet?: true)
        allow(installer).to receive(:check_conflicts).and_raise("install failed")
      end
    end

    def expect_lock_cycle(package)
      expect(package).to receive(:lock).ordered
      expect(package).to receive(:unlock).ordered
    end

    it "releases its formula locks when installation raises", :aggregate_failures do
      expect_lock_cycle(first_formula)
      expect_lock_cycle(second_formula)
      expect { first_installer.install }.to raise_error("install failed")
      expect { second_installer.install }.to raise_error("install failed")
      expect(locked).to be_empty
    end
  end

  specify "Formula is not poured from bottle when compiler specified", :uses_sandbox do
    temporary_install(TestballBottle.new, cc: "clang") do |f|
      tab = Tab.for_formula(f)
      expect(tab.compiler).to eq("clang")
    end
  end

  context "with a relocated bottle on Apple Silicon" do
    let(:test_formula) { TestballBottle.new }

    let(:installer) { described_class.new(test_formula) }

    before do
      allow(installer).to receive_messages(lock: nil, pour_bottle?: true, quiet?: true)
      allow(Hardware::CPU).to receive(:arm?).and_return(true)
      allow(test_formula.bottle_specification).to receive(:skip_relocation?).and_return(false)
    end

    specify "does not require developer tools", :aggregate_failures,
            :needs_macos do
      expect(Homebrew::Diagnostic::Checks).not_to receive(:new)
      allow(installer).to receive(:check_conflicts).and_raise("stopped after preinstall checks")

      expect { installer.install }.to raise_error("stopped after preinstall checks")
    end
  end

  describe "#finish" do
    context "with structured post-install steps" do
      let(:test_formula) { formula("finish-install-steps", url: "foo-1.0") }

      let(:installer) { described_class.new(test_formula) }

      let(:tab) { instance_double(Tab) }

      before do
        keg = instance_double(Keg, tab:)

        allow(Keg).to receive(:new).with(test_formula.prefix).and_return(keg)
        allow(installer).to receive_messages(
          build_bottle?:               false,
          caveats:                     nil,
          debug_symbols?:              false,
          fix_dynamic_linkage:         nil,
          install_service:             nil,
          link:                        nil,
          link_manual_command_warning: nil,
          only_deps?:                  false,
          quiet?:                      true,
          show_summary_heading?:       false,
          skip_post_install?:          false,
          summary:                     "summary",
          verbose?:                    false,
        )
        allow(test_formula).to receive_messages(post_install_steps_defined?: true, post_install_defined?: false,
                                                runtime_dependencies: [])
        allow(CacheStoreDatabase).to receive(:use).with(:linkage)
        allow(Homebrew::EnvConfig).to receive(:sbom?).and_return(false)
        allow(Homebrew::Install).to receive(:global_post_install)
        allow(Tab).to receive_messages(clear_cache: nil, runtime_deps_hash: [])
        allow(tab).to receive(:runtime_dependencies=)
        allow(tab).to receive(:write)
      end

      it "runs structured post-install work through the post-install subprocess", :aggregate_failures do
        expect(test_formula).to receive(:install_etc_var).ordered
        expect(test_formula).not_to receive(:run_post_install_steps)
        expect(installer).to receive(:post_install).ordered

        installer.finish
      end

      it "finishes the installation before stopping for an interrupted post-install", :aggregate_failures do
        allow(installer).to receive(:post_install).and_raise(Interrupt)
        expect(tab).to receive(:write)

        expect { installer.finish }.to raise_error(Interrupt)
        expect(described_class.installed).to include(test_formula)
      end
    end
  end

  specify "installation runs fetch before install in a shared staging directory", :uses_sandbox do
    temporary_install(TestballFetch.new) do |f|
      expect(f.prefix/"fetched").to be_a_file
    end
  end

  def fetch_formula(name)
    formula(name) do
      T.bind(self, T.class_of(Formula))
      url "foo-1.0"

      define_method(:fetch) { nil }
    end
  end

  describe "#run_fetch" do
    context "with a sandboxed fetch" do
      let(:test_formula) { fetch_formula("sandboxed-fetch") }

      let(:installer) { described_class.new(test_formula) }

      let(:sandbox) { instance_double(Sandbox).as_null_object }

      before do
        allow(test_formula).to receive(:logs).and_return(mktmpdir)
        allow(Sandbox).to receive_messages(new: sandbox, use_for?: true)
      end

      it "allows network access and protects the Cellar", :aggregate_failures do
        expect(sandbox).to receive(:allow_write_temp_and_cache).ordered
        expect(sandbox).to receive(:protect_homebrew_state).ordered
        expect(sandbox).not_to receive(:allow_write_cellar)
        expect(sandbox).not_to receive(:deny_all_network)
        installer.run_fetch
      end

      it "runs the build script in the fetch phase", :aggregate_failures do
        expect(sandbox).to receive(:run) do |*args|
          expect(args).to include(HOMEBREW_LIBRARY_PATH/"build.rb", test_formula.path)
          expect(ENV.fetch("HOMEBREW_BUILD_FETCH_PHASE")).to eq("1")
        end
        installer.run_fetch
      end
    end

    context "with the sandbox home after fetching in interactive mode", :uses_sandbox do
      let(:staging_path) { mktmpdir }

      before do
        shell = mktmpdir/"shell"
        shell.write <<~SH
          #!/bin/sh
          printf '%s %s' "$(cat fetched)" "$HOME" > shell.out
        SH
        shell.chmod 0755
        ENV["SHELL"] = shell.to_s
        ENV["HOMEBREW_NO_INSTALL_FROM_API"] = "1"
        installer = described_class.new(TestballFetch.new, interactive: true)
        staging_path
        installer.fetch

        installer.run_fetch(staging_path:)
      end

      it "opens a shell" do
        shell_out = staging_path.glob("**/shell.out").fetch(0)
        home = shell_out.dirname/".brew_home"
        expect(shell_out.read).to eq("#{home} #{home}")
      end
    end
  end

  def stub_post_install_sandbox(installer, formula, network_access: false)
    sandbox = instance_double(Sandbox).as_null_object

    allow(installer).to receive(:post_install_formula_path).and_return(formula.path)
    allow(formula).to receive_messages(logs: mktmpdir, network_access_allowed?: network_access)
    allow(Sandbox).to receive_messages(new: sandbox, use_for?: true)
    sandbox
  end

  describe "#post_install" do
    context "with structured post-install steps" do
      let(:test_formula) do
        formula("sandboxed-install-steps") do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"

          post_install_steps { touch "state", base: :var }
        end
      end

      let(:installer) { described_class.new(test_formula) }

      let(:sandbox) { stub_post_install_sandbox(installer, test_formula) }

      it "runs structured post-install steps inside the formula sandbox", :aggregate_failures do
        expect(Sandbox).to receive(:with_preserved_brew_file).and_yield
        expect(sandbox).to receive(:add_install_hook_rules).with(network_access_allowed: false)
        script = HOMEBREW_LIBRARY_PATH/"postinstall.rb"
        expect(sandbox).to receive(:run) { |*args| expect(args).to include(script, test_formula.path) }
        installer.post_install
      end
    end

    context "when the launcher selects an API formula name" do
      before do
        (HOMEBREW_PREFIX/"bin").mkpath
        (HOMEBREW_PREFIX/"bin/brew").make_symlink HOMEBREW_BREW_FILE
        write_test_file(CoreTap.instance.new_formula_path("testball"), <<~RUBY)
          class Testball < Formula
            url "https://example.com/testball-1.0.tar.gz"
            post_install_steps do
              touch "api-postinstall-ran", base: :var
            end
          end
        RUBY
        formula = Formulary.factory("testball")
        allow(formula).to receive_messages(loaded_from_api?: true, any_installed_prefix: mktmpdir)
        installer = described_class.new(formula)
        allow(Sandbox).to receive(:use_for?).with("running post-install",
                                                  warn_without_sandbox: true).and_return(false)
        allow(Sandbox).to receive(:full_write_isolation?).and_return(false)
        installer.post_install
      end

      after { FileUtils.rm_f HOMEBREW_PREFIX/"var/api-postinstall-ran" }

      it "runs declarative post-install steps" do
        expect(HOMEBREW_PREFIX/"var/api-postinstall-ran").to be_a_file
      end
    end

    context "with a new shared libexec directory" do
      let(:test_formula) { formula("libexec-postinstall", url: "foo-1.0") }
      let(:installer) { described_class.new(test_formula) }
      let(:sandbox) { stub_post_install_sandbox(installer, test_formula) }
      let(:libexec) { HOMEBREW_PREFIX/"libexec" }

      before { stub_const("HOMEBREW_PREFIX", mktmpdir) }

      it "creates libexec before granting write access", :aggregate_failures do
        expect(Sandbox).to receive(:with_preserved_brew_file).and_yield
        expect(sandbox).to receive(:allow_write_path).with(libexec) { expect(libexec).to be_a_directory }
        expect(sandbox).to receive(:run)
        installer.post_install
        expect(libexec).to be_writable
      end
    end

    context "with a read-only prefix without libexec" do
      let(:sandbox) { instance_double(Sandbox).as_null_object }

      before do
        stub_const("HOMEBREW_PREFIX", mktmpdir)
        HOMEBREW_PREFIX.chmod 0555
        skip "The current user can still write to the prefix." if HOMEBREW_PREFIX.writable?
        allow(Sandbox).to receive_messages(new: sandbox, use_for?: true, full_write_isolation?: true)
      end

      it "runs post-install when a read-only prefix lacks libexec", :aggregate_failures do
        expect(sandbox).not_to receive(:allow_write_path).with(satisfy { |path| path.to_s.end_with?("/libexec") })
        expect(sandbox).to receive(:run)

        described_class.new(Testball.new).post_install
      end
    end

    context "with a symlink to the original brew executable" do
      let(:prefix) { mktmpdir }

      let(:brew_file) { prefix/"bin/brew" }

      let(:original_target) { brew_file.readlink }

      let(:original_directory_mode) { brew_file.dirname.stat.mode & 07777 }

      before do
        stub_const("HOMEBREW_PREFIX", prefix)
        original_brew_file = write_test_file(prefix/"Homebrew/bin/brew", "#!/bin/sh\n")
        brew_file.make_relative_symlink original_brew_file

        original_target

        original_directory_mode

        formula = formula("replace-brew-postinstall", url: "foo-1.0")
        installer = described_class.new(formula)
        sandbox = stub_post_install_sandbox(installer, formula, network_access: true)
        allow(Sandbox).to receive(:full_write_isolation?).and_return(false)
        allow(sandbox).to receive(:run) do
          FileUtils.rm_f brew_file
          brew_file.write "malicious\n"
          brew_file.dirname.chmod 0500
        end

        installer.post_install
      end

      it "restores bin/brew after a Landlock-sandboxed post-install replaces it", :aggregate_failures do
        expect(brew_file).to be_a_symlink
        expect(brew_file.readlink).to eq(original_target)
        expect(brew_file.dirname.stat.mode & 07777).to eq(original_directory_mode)
      end
    end

    context "when the step does not complete" do
      let(:installer) { described_class.new(Testball.new) }

      before { allow(Sandbox).to receive(:with_preserved_brew_file).and_yield }

      it "stops after showing how to run it again when interrupted", :aggregate_failures do
        allow(Sandbox).to receive(:run_or_fork).and_raise(Interrupt)
        expect { installer.post_install }.to raise_error(Interrupt)
          .and output(/brew postinstall testball/).to_stdout
          .and output(/did not complete successfully/).to_stderr
      end

      it "only warns when it fails", :aggregate_failures do
        allow(Sandbox).to receive(:run_or_fork).and_raise(RuntimeError, "boom")
        expect { installer.post_install }
          .to output(/brew postinstall testball/).to_stdout
          .and output(/did not complete successfully/).to_stderr
      end
    end
  end

  describe "#post_install_formula_path" do
    it "compares installed versions without evaluating installed recipes" do
      formula = formula("installed-version", url: "foo-1.0")
      installer = described_class.new(formula)
      (formula.prefix/".brew").mkpath
      formula.path.dirname.mkpath
      formula.path.write("# current recipe")
      allow(formula).to receive(:any_installed_prefix).and_return(formula.prefix)
      allow(Formulary).to receive(:factory).and_raise("Recipe evaluation is not permitted")

      expect(installer.post_install_formula_path).to eq(formula.path)
    end

    it "uses the API formula for structured-only post-installs" do
      formula = formula("api-install-steps", url: "foo-1.0")
      installer = described_class.new(formula)

      allow(formula).to receive_messages(any_installed_prefix: mktmpdir, loaded_from_api?: true,
                                         post_install_defined?: false)

      expect(installer.post_install_formula_path).to eq(formula.full_name)
    end

    it "uses the keg formula for API post-installs with Ruby hooks" do
      formula = formula("api-post-install-hook", url: "foo-1.0")
      installer = described_class.new(formula)
      installed_prefix = mktmpdir

      allow(formula).to receive_messages(any_installed_prefix: installed_prefix, loaded_from_api?: true,
                                         post_install_defined?: true)

      expect(installer.post_install_formula_path).to eq(installed_prefix/".brew/api-post-install-hook.rb")
    end
  end

  describe "#determine_bottle_tab_attributes" do
    context "with a bottle containing padded dependency metadata" do
      let(:f) do
        formula "padded-bottle-metadata" do
          T.bind(self, T.class_of(Formula))
          url "padded-bottle-metadata-1.0"
          depends_on "dependency"
        end
      end

      let!(:installer) { described_class.new(f) }

      let(:dependency) { f.deps.fetch(0) }

      before do
        runtime_dependency = { "full_name" => "dependency", "version" => "2.0", "revision" => "1" }
        bottle = instance_double(
          Bottle,
          tab_attributes: {
            "runtime_dependencies" => [runtime_dependency],
            "built_on"             => { "os_version" => "macOS 15" },
          },
          tag:            Utils::Bottles.tag,
        )
        allow(installer).to receive(:api_bottle).and_return(bottle)
        dependency
        dependency_formula = instance_double(Formula, deps: [], name: "dependency", full_name: "dependency")
        allow(dependency).to receive(:to_formula).and_return(dependency_formula)
        build_options = BuildOptions.new(Options.new, Options.new)
        allow(installer).to receive_messages(effective_build_options_for: build_options, install_bottle_for?: true)

        installer.determine_bottle_tab_attributes
      end

      it "uses dependency metadata from the selected API bottle" do
        expect(dependency).to receive(:satisfied?).with(
          minimum_version:   Version.new("2.0"),
          minimum_revision:  1,
          bottle_os_version: "macOS 15",
        ).and_return(false)
        installer.expand_dependencies_for_formula(f)
      end
    end
  end

  describe "#pour" do
    def bottle_cellar = :any_skip_relocation
    subject(:installer) { Class.new(described_class).new(f) }

    let(:f) do
      cellar = bottle_cellar
      formula("missing-bottle-tab") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/missing-bottle-tab-1.0.tar.gz"

        bottle do
          sha256 cellar:,
                 Utils::Bottles.tag.to_sym => "d7b9f4e8bf83608b71fe958a99f19f2e5e68bb2582965d32e41759c24f1aef97"
        end
      end
    end
    let(:downloader) { instance_double(AbstractDownloadStrategy, basename: "missing-bottle-tab", stage: nil) }
    let(:downloadable) { instance_double(Resource, downloader:) }
    let(:tab) do
      instance_double(Tab, changed_files: nil, linkage_files: nil, binary_relocation_files: nil,
                      built_prefix:, padded_prefix: padded_prefix?, source: { "versions" => {} },
                      write: nil).as_null_object
    end
    let(:keg) { instance_double(Keg) }

    def built_prefix = nil
    def padded_prefix? = false

    before do
      allow(installer).to receive(:downloadable).and_return(downloadable)
      allow(Utils::Bottles).to receive(:load_tab).with(f).and_return(tab)
      allow(Tab).to receive(:clear_cache)
      allow(Keg).to receive(:new).with(f.prefix).and_return(keg)
      allow(keg).to receive(:replace_placeholders_with_locations)
      allow(keg).to receive(:relativize_prefix_symlinks!)
      allow(f.bottle_specification).to receive(:skip_relocation?).with(tab:).and_return(true)
    end

    shared_context "with a bottle" do
      subject(:downloadable) do
        bottle_spec = BottleSpecification.new
        bottle_spec.root_url("https://example.com")
        bottle_spec.sha256(cellar: :any_skip_relocation, Utils::Bottles.tag.to_sym => "0" * 64)
        bottle = Bottle.new(nil, bottle_spec, Utils::Bottles.tag,
                            name: "missing-bottle-tab", pkg_version: PkgVersion.new(Version.new("1.0"), 0))
        allow(bottle).to receive(:downloader).and_return(downloader)
        bottle
      end

      let(:downloader) { super() }
      let(:keg) { super() }

      before { allow(keg).to receive(:optlinked?).and_return(false) }
    end

    context "with a bottle" do
      include_context "with a bottle"

      def test_keg = downloadable.staged_path_from_download_queue

      it "moves a queue-staged keg into the Cellar when its marker and keg are genuine" do
        marker = downloadable.staged_path_from_download_queue_marker
        test_keg.mkpath
        FileUtils.ln_s(test_keg, marker)

        installer.pour

        expect([f.prefix.directory?, test_keg.exist?, marker.symlink?]).to eq([true, false, false])
      end
    end

    context "with a bottle and a marker pointing outside the keg" do
      subject(:calls) { [] }

      include_context "with a bottle"

      before do
        keg = downloadable.staged_path_from_download_queue
        marker = downloadable.staged_path_from_download_queue_marker
        keg.mkpath
        FileUtils.ln_s(mktmpdir, marker)

        allow(downloadable).to receive(:stage) { calls << [:stage, marker.symlink?, keg.exist?] }
      end

      it "discards it before staging the bottle afresh" do
        installer.pour

        expect(calls).to eq([[:stage, false, false]])
      end
    end

    context "with a bottle the download queue did not verify" do
      subject(:calls) { [] }

      include_context "with a bottle"

      def unfetchable_manifest
        manifest = instance_double(Resource::BottleManifest, downloaded_and_valid?: false)
        allow(manifest).to receive(:fetch).and_raise(DownloadError.new(downloadable, RuntimeError.new("timed out")))
        manifest
      end

      def listed_manifest
        manifest = instance_double(Resource::BottleManifest, downloaded_and_valid?: false)
        allow(manifest).to receive(:fetch).with(quiet: true) { calls << :fetch_manifest }
        manifest
      end

      before do
        allow(installer).to receive(:verify_bottle_attestation?).and_return(true)
        allow(downloadable).to receive(:fetch_tab)
        allow(downloadable).to receive(:github_packages_platform_manifest_resource).and_return(nil)
        allow(Utils::Attestation).to receive(:check_attestation) { calls << :verify }
        allow(downloadable).to receive(:stage) { calls << :stage }
      end

      it "verifies its attestation before staging it" do
        installer.pour

        expect(calls).to eq([:verify, :stage])
      end

      it "does not stage it when its attestation is rejected" do
        allow(Utils::Attestation).to receive(:check_attestation).and_raise(CannotInstallFormulaError)

        expect { installer.pour }.to raise_error(CannotInstallFormulaError)
      end

      it "does not verify it again once the queue has" do
        downloadable.verified!
        installer.pour

        expect(calls).to eq([:stage])
      end

      it "does not verify it when verification is off" do
        allow(installer).to receive(:verify_bottle_attestation?).and_return(false)
        installer.pour

        expect(calls).to eq([:stage])
      end

      it "verifies and stages it when a tap that need not attest cannot fetch its manifest" do
        allow(downloadable).to receive(:github_packages_platform_manifest_resource).and_return(unfetchable_manifest)
        allow(Homebrew::Attestation).to receive(:attesting_tap?).with(downloadable).and_return(false)
        installer.pour

        expect(calls).to eq([:verify, :stage])
      end

      it "verifies and stages it when a tap that need not attest cannot fetch its index" do
        allow(downloadable).to receive(:fetch_tab).and_raise(DownloadError.new(downloadable, RuntimeError.new("404")))
        allow(Homebrew::Attestation).to receive(:attesting_tap?).with(downloadable).and_return(false)
        installer.pour

        expect(calls).to eq([:verify, :stage])
      end

      it "fetches the manifest that its index, fetched with its tab, lists" do
        allow(downloadable).to receive(:fetch_tab) do
          allow(downloadable).to receive(:github_packages_platform_manifest_resource).and_return(listed_manifest)
        end
        installer.pour
        expect(calls).to eq([:fetch_manifest, :verify, :stage])
      end

      it "does not stage it when a tap that attests cannot fetch its manifest" do
        allow(downloadable).to receive(:github_packages_platform_manifest_resource).and_return(unfetchable_manifest)
        allow(Homebrew::Attestation).to receive(:attesting_tap?).with(downloadable).and_return(true)

        expect { installer.pour }.to raise_error(DownloadError)
      end
    end

    it "retargets absolute symlinks from the prefix the bottle was built for" do
      cellar = Utils::Bottles.tag.default_cellar
      expect(keg).to receive(:relativize_prefix_symlinks!).with(prefix: Pathname(cellar).parent.to_s, cellar:)

      installer.pour
    end

    it "preserves the skip-linkage decision for the default bottle domain" do
      expect(keg).to receive(:replace_placeholders_with_locations)
        .with(nil, skip_linkage: true, linkage_files: nil, fix_linkage: false)

      installer.pour
    end

    it "relocates dynamic linkage without metadata from a bottle mirror" do
      ENV["HOMEBREW_BOTTLE_DOMAIN"] = "https://mirror.example.com"

      expect(keg).to receive(:replace_placeholders_with_locations)
        .with(nil, skip_linkage: false, linkage_files: nil, fix_linkage: false)

      installer.pour
    end

    it "explains how a bottle mirror can provide metadata once per invocation" do
      ENV["HOMEBREW_BOTTLE_DOMAIN"] = "https://mirror.example.com"

      expect { 2.times { installer.pour } }.to output(satisfy do |stderr|
        stderr.scan("OCI registry proxy").one? &&
          stderr.include?("sh.brew.tab") && stderr.include?("HOMEBREW_ARTIFACT_DOMAIN")
      end).to_stderr
    end

    context "when the formula has no bottle stanza" do
      let(:f) { formula("local", url: "https://brew.sh/local-1.0.tar.gz") }
      let(:tab) do
        Tab.new(built_prefix: "/short", source: { "versions" => {} }, binary_relocation_files: [],
                bottle_relocatable: true)
      end

      before do
        allow(tab).to receive(:write)
        allow(f).to receive(:local_bottle_path).and_return(Pathname("local.bottle.tar.gz"))
      end

      it "replaces placeholders without patching a relocatable local bottle", :aggregate_failures do
        expect(keg).to receive(:replace_placeholders_with_locations)
        expect(keg).not_to receive(:relocate_build_prefix)

        installer.pour
      end

      it "keeps the length check for older local bottles with an empty file list" do
        allow(tab).to receive(:bottle_relocatable).and_return(nil)
        expect(keg).to receive(:relocate_build_prefix).with(keg, "/short", HOMEBREW_PREFIX, files: []).and_return([])

        installer.pour
      end

      it "does not allow a manifest to override a pinned cellar" do
        allow(f).to receive(:local_bottle_path).and_return(nil)
        expect(keg).to receive(:relocate_build_prefix).with(keg, "/short", HOMEBREW_PREFIX, files: []).and_return([])

        installer.pour
      end
    end

    context "with a padded bottle" do
      def bottle_cellar = Utils::Bottles.tag.default_cellar
      def built_prefix = "/#{"p" * 63}"
      def padded_prefix? = true

      it "patches the recorded build prefix without the legacy opt-in", :aggregate_failures do
        relocated_files = [Pathname("bin/test")]
        expect(keg).to receive(:relocate_build_prefix)
          .with(keg, built_prefix, HOMEBREW_PREFIX, files: nil)
          .and_return(relocated_files)
        expect(tab).to receive(:relocated_build_prefix=).with(built_prefix)
        expect(tab).to receive(:relocated_files=).with(relocated_files)

        installer.pour
      end
    end

    context "with an :any_shorter bottle" do
      def bottle_cellar = :any_shorter

      it "patches the default build prefix when the tab omits it" do
        prefix = Pathname(Utils::Bottles.tag.default_cellar).parent.to_s
        expect(keg).to receive(:relocate_build_prefix)
          .with(keg, prefix, HOMEBREW_PREFIX, files: nil)
          .and_return([])

        installer.pour
      end
    end

    context "with a legacy bottle from a longer prefix" do
      def bottle_cellar = "#{HOMEBREW_PREFIX}-longer/Cellar"

      it "patches the build prefix by default" do
        prefix = Pathname(bottle_cellar).parent.to_s
        expect(keg).to receive(:relocate_build_prefix).with(keg, prefix, HOMEBREW_PREFIX, files: nil).and_return([])

        installer.pour
      end
    end
  end

  describe "#pour_bottle? with a bottle built for another prefix" do
    def installer_for_cellar(cellar)
      f = formula("pinned-bottle") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/pinned-bottle-1.0.tar.gz"

        bottle do
          root_url "https://example.com/bottles"
          sha256 cellar:,
                 Utils::Bottles.tag.to_sym => "d7b9f4e8bf83608b71fe958a99f19f2e5e68bb2582965d32e41759c24f1aef97"
        end
      end
      Class.new(described_class).new(f)
    end

    it "states when the prefix is too long to relocate the bottle" do
      installer = installer_for_cellar("/short/Cellar")
      prefix = HOMEBREW_PREFIX.to_s
      message = "Your prefix `#{prefix}` is #{prefix.length} characters long, but this bottle can only be " \
                "relocated to a prefix with a maximum length of 6 characters."

      expect { installer.pour_bottle?(output_warning: true) }
        .to output(satisfy { |stderr| stderr.include?(message) && stderr.exclude?("bytes") }).to_stderr
    end

    it "pours a bottle built for a longer prefix by default" do
      installer = installer_for_cellar("#{HOMEBREW_PREFIX}-longer/Cellar")

      expect(installer.pour_bottle?(output_warning: true)).to be true
    end

    it "states when build prefix relocation is disabled" do
      ENV["HOMEBREW_NO_RELOCATE_BUILD_PREFIX"] = "1"
      installer = installer_for_cellar("#{HOMEBREW_PREFIX}-longer/Cellar")

      expect { installer.pour_bottle?(output_warning: true) }
        .to output(/HOMEBREW_NO_RELOCATE_BUILD_PREFIX/).to_stderr
    end
  end

  describe "#build_bottle_postinstall" do
    let(:f) do
      formula "bottle-config" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
    end
    let(:config_file) { HOMEBREW_PREFIX/"etc/bottle-config.conf" }

    before do
      FileUtils.rm_rf f.rack
      FileUtils.rm_f config_file
      FileUtils.rm_f Pathname("#{config_file}.default")
    end

    after do
      FileUtils.rm_rf f.rack
      FileUtils.rm_f config_file
      FileUtils.rm_f Pathname("#{config_file}.default")
    end

    it "stores new prefix config where install_etc_var restores it from" do
      installer = described_class.new(f)
      installer.build_bottle_preinstall
      write_test_file(config_file, "new\n")

      installer.build_bottle_postinstall

      expect((f.bottle_prefix/"etc/bottle-config.conf").read).to eq("new\n")
    end
  end

  describe "#verify_deps_exist" do
    it "does not install an untapped dependency tap", :aggregate_failures do
      formula = Testball.new
      installer = described_class.new(formula)
      tap = instance_double(Tap, user: "user", repository: "repo", to_s: "user/repo", installed?: false)

      allow(installer).to receive(:compute_dependencies).and_raise(TapFormulaUnavailableError.new(tap, "foo"))

      expect(tap).not_to receive(:ensure_installed!)

      expect { installer.verify_deps_exist }
        .to raise_error(TapFormulaUnavailableError, /If you trust this tap/) { |error|
          expect(error.dependent).to eq(formula.full_name)
        }
    end
  end

  describe "#fetch_bottle_tab" do
    let(:deno) do
      formula("deno") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/deno-2.7.11.tar.gz"

        bottle do
          root_url HOMEBREW_BOTTLE_DEFAULT_DOMAIN
          sha256 cellar: :any_skip_relocation,
                 Utils::Bottles.tag.to_sym => "d7b9f4e8bf83608b71fe958a99f19f2e5e68bb2582965d32e41759c24f1aef97"
        end
      end
    end

    context "with a cached manifest" do
      let(:installer) { described_class.new(deno) }

      let(:manifest_resource) { installer.selected_bottle&.github_packages_manifest_resource }

      let(:cached_download) { manifest_resource&.cached_download }

      before do
        installer.download_queue = instance_double(Homebrew::DownloadQueue)
        allow(manifest_resource).to receive(:downloaded?).and_return(true)

        allow(installer.download_queue).to receive(:enqueue)
      end

      it "verifies the cached download quietly", :aggregate_failures do
        expect(manifest_resource).to receive(:verify_download_integrity).with(cached_download) do
          expect(Context.current.quiet?).to be(true)
        end
        installer.fetch_bottle_tab(enqueue: true)
      end

      it "keeps a valid download without requeueing", :aggregate_failures do
        allow(manifest_resource).to receive(:verify_download_integrity)
        expect(manifest_resource).not_to receive(:clear_cache)
        expect(installer.download_queue).not_to receive(:enqueue)
        installer.fetch_bottle_tab(enqueue: true)
      end

      it "verifies invalid manifests quietly", :aggregate_failures do
        expect(manifest_resource).to receive(:verify_download_integrity) do
          expect(Context.current.quiet?).to be(true)
          raise Resource::BottleManifest::Error
        end
        installer.fetch_bottle_tab(enqueue: true)
      end

      it "requeues an invalid manifest" do
        allow(manifest_resource).to receive(:verify_download_integrity).and_raise(Resource::BottleManifest::Error)
        expect(installer.download_queue).to receive(:enqueue).with(manifest_resource)
        installer.fetch_bottle_tab(enqueue: true)
      end

      it "clears stale annotations and requeues the invalid manifest", :aggregate_failures do
        manifest_resource&.manifest_annotations = {}
        allow(manifest_resource).to receive(:verify_download_integrity).and_raise(Resource::BottleManifest::Error)
        expect(installer.download_queue).to receive(:enqueue).with(manifest_resource).once
        installer.fetch_bottle_tab(enqueue: true)
        # Read the raw ivar: the private memoising reader would re-parse the manifest.
        # rubocop:disable Homebrew/NoInstanceVariableAccessInTests
        expect(manifest_resource&.instance_variable_get(:@manifest_annotations)).to be_nil
        # rubocop:enable Homebrew/NoInstanceVariableAccessInTests
      end
    end

    context "without the download queue" do
      let(:installer) { described_class.new(deno) }

      it "fetches the bottle's tab straight away" do
        expect(installer.selected_bottle).to receive(:fetch_tab).with(quiet: true)

        installer.fetch_bottle_tab(quiet: true)
      end

      it "carries on without a tab when the bottle manifest is unavailable" do
        allow(installer.selected_bottle).to receive(:fetch_tab).and_raise(Resource::BottleManifest::Error)

        expect { installer.fetch_bottle_tab }.not_to raise_error
      end
    end
  end

  describe "#enqueue_fetch" do
    let(:formula) { TestballBottle.new }
    let(:installer) { described_class.new(formula) }
    let(:download_queue) { instance_double(Homebrew::DownloadQueue) }
    let(:bottle) { instance_double(Bottle, cached_download: HOMEBREW_CACHE/"downloads/testball-bottle") }

    before do
      installer.download_queue = download_queue

      allow(Homebrew::EnvConfig).to receive(:no_verify_attestations?).and_return(true)
      allow(installer).to receive(:previously_fetched_formula)
      allow(installer).to receive(:pour_bottle?).with(output_warning: true).and_return(true)
      allow(installer).to receive(:downloadable).and_return(bottle)
      allow(installer).to receive(:fetch_bottle_tab)
    end

    it "starts a bottle download before enqueueing dependencies after the prelude", :aggregate_failures do
      installer.ran_prelude = true

      expect(download_queue).to receive(:enqueue).with(bottle, check_attestation: false, stage: false).ordered
      expect(installer).to receive(:fetch_dependencies).ordered
      expect(download_queue).to receive(:enqueue).with(bottle, check_attestation: false).ordered

      installer.enqueue_fetch
    end

    it "resolves dependencies before enqueueing a bottle without the prelude", :aggregate_failures do
      expect(installer).to receive(:fetch_dependencies).ordered
      expect(installer).to receive(:fetch_bottle_tab).with(enqueue: true).ordered
      expect(download_queue).to receive(:enqueue).with(bottle, check_attestation: false).ordered

      installer.enqueue_fetch
    end

    it "does not requeue a bottle already enqueued by the prelude fetch", :aggregate_failures do
      allow(installer).to receive(:pour_bottle?).and_return(true)
      expect(download_queue).to receive(:enqueue).with(bottle, check_attestation: false, stage: true).once
      installer.prelude_fetch

      expect(installer).to receive(:fetch_dependencies)

      installer.enqueue_fetch
    end

    it "removes the cached bottle when the formula cannot be installed", :aggregate_failures do
      cached_download = bottle.cached_download
      cached_download.dirname.mkpath
      FileUtils.touch cached_download
      allow(installer).to receive(:fetch_dependencies)
      allow(download_queue).to receive(:enqueue).and_raise(CannotInstallFormulaError)

      expect { installer.enqueue_fetch }.to raise_error(CannotInstallFormulaError)
      expect(cached_download).not_to exist
    end

    context "when verifying attestations" do
      let(:formula) { TestballBottle.new(tap: CoreTap.instance) }

      before do
        allow(Homebrew::EnvConfig).to receive(:no_verify_attestations?).and_return(false)
      end

      it "enqueues bottle attestation verification", :aggregate_failures do
        expect(installer).to receive(:fetch_dependencies).ordered
        expect(installer).to receive(:fetch_bottle_tab).with(enqueue: true).ordered
        expect(download_queue).to receive(:enqueue).with(bottle, check_attestation: true).ordered

        installer.enqueue_fetch
      end

      it "enqueues a third-party tap's bottle with verification of whatever attestation it has" do
        allow(formula).to receive(:tap).and_return(Tap.fetch("thirdparty", "tap"))
        allow(installer).to receive(:fetch_dependencies)
        expect(download_queue).to receive(:enqueue).with(bottle, check_attestation: true)

        installer.enqueue_fetch
      end

      test_each_hash({ "by default"                             => true,
                       "with `HOMEBREW_NO_VERIFY_ATTESTATIONS`" => false }) do |setting, verifies|
        it "enqueues a bottle #{setting} with attestation verification #{verifies}" do
          allow(Homebrew::EnvConfig).to receive(:no_verify_attestations?).and_call_original
          ENV["HOMEBREW_NO_VERIFY_ATTESTATIONS"] = ("1" unless verifies)
          allow(installer).to receive(:fetch_dependencies)
          expect(download_queue).to receive(:enqueue).with(bottle, check_attestation: verifies)

          installer.enqueue_fetch
        end
      end

      it "enqueues attestation verification for cached bottles" do
        allow(bottle.cached_download).to receive(:exist?).and_return(true)
        allow(installer).to receive(:fetch_dependencies)

        expect(download_queue).to receive(:enqueue).with(bottle, check_attestation: true)

        installer.enqueue_fetch
      end

      it "enqueues attestation verification before staging cached bottles" do
        allow(bottle.cached_download).to receive(:exist?).and_return(true)

        expect(download_queue).to receive(:enqueue).with(bottle, check_attestation: true, stage: true)

        installer.enqueue_bottle_download(stage: true)
      end
    end
  end

  describe "linking defaults" do
    it "does not link non-keg-only formulae when link_keg is false" do
      ordinary_formula = formula "homebrew-link-default" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end

      expect(described_class.new(ordinary_formula, link_keg: false).link_keg).to be false
    end

    it "keeps an installed but unlinked dependency unlinked" do
      dependency_formula = formula("homebrew-link-default-installed-dependency", url: "foo-1.0")
      allow(dependency_formula).to receive(:any_version_installed?).and_return(true)
      dependency = Dependency.new(dependency_formula.name)
      child_installer, = described_class.new(Testball.new).prepare_dependency(dependency, dependency_formula)

      expect(child_installer.link_keg).to be false
    end

    context "with an unlinked dependency" do
      let(:dependency_formula) { formula("homebrew-link-default-dependency", url: "foo-1.0") }

      let(:dependency) do
        instance_double(Dependency, to_formula: dependency_formula, name: dependency_formula.name,
                                                 options: Options.new)
      end

      let(:child_installer) do
        installer = described_class.new(Testball.new)
        # Sorbet doesn't like `T.let(nil, T.nilable(described_class))`, but the
        # RuboCop will always autocorrect to that.
        # rubocop:disable RSpec/DescribedClass
        child_installer = T.let(nil, T.nilable(FormulaInstaller))
        # rubocop:enable RSpec/DescribedClass

        allow(dependency_formula).to receive_messages(
          linked_keg:                instance_double(Pathname, directory?: false),
          latest_version_installed?: false,
          tap:                       nil,
          any_version_installed?:    false,
        )
        allow(installer).to receive(:oh1)
        allow(described_class).to receive(:new).and_wrap_original do |original, formula, **kwargs|
          instance = original.call(formula, **kwargs)
          next instance if formula != dependency_formula

          child_installer = instance
          allow(instance).to receive_messages(prelude: true, install: true, finish: true)
          instance
        end

        installer.install_dependency(dependency)
        child_installer
      end

      it "links non-keg-only dependencies even when they were not previously linked", :aggregate_failures do
        expect(child_installer).not_to be_installed_on_request
        expect(child_installer&.link_keg).to be true
      end
    end
  end

  describe "#prepare_dependency" do
    let(:dependency_formula) do
      formula "homebrew-outdated-keg-only-dependency" do
        T.bind(self, T.class_of(Formula))
        url "foo-2.0"
        keg_only "testing"
      end
    end

    test_each([true, false]) do |on_request|
      context "with an outdated keg-only dependency installed with on_request=#{on_request}" do
        before do
          old_prefix = dependency_formula.rack/"1.0"
          old_prefix.mkpath
          tab = Tab.empty
          tab.tabfile = old_prefix/AbstractTab::FILENAME
          tab.installed_on_request = on_request
          tab.write
          Keg.new(old_prefix).optlink
        end

        it "preserves on_request when upgrading it as a dependency" do
          dependency = instance_double(Dependency, options: Options.new)
          installer, = described_class.new(Testball.new).prepare_dependency(dependency, dependency_formula)

          expect(installer.installed_on_request?).to be(on_request)
        end
      end
    end

    context "with a linked dependency" do
      let(:linked_formula) { formula("homebrew-linked-dependency", url: "foo-1.0") }

      before do
        (linked_formula.prefix/"bin").mkpath
        FileUtils.touch linked_formula.prefix/"bin/homebrew-linked-dependency"
        Keg.new(linked_formula.prefix).link
      end

      it "keeps it linked" do
        dependency = instance_double(Dependency, options: Options.new)
        installer, = described_class.new(Testball.new).prepare_dependency(dependency, linked_formula)

        expect(installer.link_keg).to be(true)
      end
    end
  end

  describe "#verified_dependency_installers" do
    let(:installer) { described_class.new(Testball.new) }

    let!(:good_installer) do
      broken, failed, good = Array.new(3) { instance_double(Dependency, to_formula: instance_double(Formula)) }
      allow(installer).to receive(:compute_dependencies).with(use_cache: false).and_return([broken, failed, good])
      allow(installer).to receive(:prepare_dependency).with(broken, broken.to_formula).and_raise(JSON::ParserError)
      failed_installer, good_installer = [failed, good].map do |dep|
        child = instance_double(described_class, downloadable: instance_double(Downloadable))
        allow(installer).to receive(:prepare_dependency).with(dep, dep.to_formula).and_return([child, nil, nil])
        child
      end
      allow(installer.download_queue).to receive(:downloaded_and_verified?).with(failed_installer.downloadable)
                                                                           .and_return(false)
      allow(installer.download_queue).to receive(:downloaded_and_verified?).with(good_installer.downloadable)
                                                                           .and_return(true)
      good_installer
    end

    it "skips corrupt receipts and failed downloads while keeping verified dependencies" do
      expect(installer.verified_dependency_installers).to eq([good_installer])
    end
  end

  describe "#install_dependency" do
    let(:dependency_formula) do
      formula "outdated-dependency" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
    end
    let(:dependency) do
      instance_double(Dependency, to_formula: dependency_formula, name: dependency_formula.name,
                                  options: Options.new)
    end
    let(:installer) { described_class.new(Testball.new) }

    before do
      allow(dependency_formula).to receive_messages(
        linked_keg:                instance_double(Pathname, directory?: false, symlink?: false),
        latest_version_installed?: false,
        tap:                       nil,
        any_version_installed?:    true,
        outdated?:                 true,
      )
      allow(described_class).to receive(:new).and_wrap_original do |original, formula, **kwargs|
        instance = original.call(formula, **kwargs)
        next instance if formula != dependency_formula

        allow(instance).to receive_messages(prelude: true, install: true, finish: true)
        instance
      end
    end

    test_each([true, false]) do |verified|
      context "with download verification set to #{verified}" do
        let(:calls) { [] }

        before do
          allow(dependency).to receive(:implicit?).and_return(true)
          allow(installer).to receive_messages(expand_dependencies: [dependency], expand_requirements: {},
                                               pour_bottle?: false, check_requirements: nil)
          installer.compute_dependencies
          allow(installer).to receive(:fetch_dependencies)
          child = described_class.new(dependency_formula)
          allow(installer).to receive(:prepare_dependency).and_return([child, nil, nil])
          allow(installer.download_queue).to receive(:downloaded_and_verified?) do
            raise IOError unless verified

            true
          end

          allow(Utils::Analytics).to receive(:report_installs).with(formulae: [child]) { calls << :report }
          allow(child).to receive(:install) { calls << :install }

          installer.install_fetch_deps
        end

        it "installs the implicit dependency" do
          expect(calls).to eq(verified ? [:report, :install] : [:install])
        end
      end
    end

    it "reports an outdated dependency as upgrading" do
      expect(installer).to receive(:oh1)
        .with("Upgrading testball dependency: #{Formatter.identifier(dependency_formula.name)} (1.0)")

      installer.install_dependency(dependency)
    end

    it "reports the version an outdated dependency is upgraded from" do
      old_keg = HOMEBREW_CELLAR/"outdated-dependency/0.9"
      old_keg.mkpath
      allow(dependency_formula).to receive_messages(optlinked?: true, opt_prefix: old_keg)

      expect(installer).to receive(:oh1)
        .with("Upgrading testball dependency: #{Formatter.identifier(dependency_formula.name)} (0.9 -> 1.0)")

      installer.install_dependency(dependency)
    end

    it "reads the old version before moving the installed latest keg aside" do
      dependency_formula.prefix.mkpath
      dependency_formula.opt_prefix.parent.mkpath
      dependency_formula.opt_prefix.make_symlink(dependency_formula.prefix)
      allow(dependency_formula).to receive(:latest_version_installed?).and_return(true)
      allow(installer).to receive(:oh1)

      expect { installer.install_dependency(dependency) }.not_to raise_error
    end

    it "reports the version a new dependency is installed at" do
      allow(dependency_formula).to receive(:outdated?).and_return(false)

      expect(installer).to receive(:oh1)
        .with("Installing testball dependency: #{Formatter.identifier(dependency_formula.name)} (1.0)")

      installer.install_dependency(dependency)
    end

    it "refuses to replace a dependency installed from another tap" do
      dependency_formula.prefix.mkpath
      tab = Tab.empty
      tab.tabfile = dependency_formula.prefix/AbstractTab::FILENAME
      tab.source["tap"] = "homebrew-other/tap"
      tab.write
      allow(dependency_formula).to receive_messages(latest_version_installed?: true, tap: CoreTap.instance)

      expect { installer.install_dependency(dependency) }.to raise_error(SystemExit).and output(<<~EOS).to_stderr
        Error: outdated-dependency is already installed from homebrew-other/tap!
        Please `brew uninstall outdated-dependency` first.
      EOS
    end

    it "keeps the new keg without a backup when post-install is interrupted", :aggregate_failures do
      prefix = dependency_formula.prefix
      (prefix/"old").mkpath
      child = described_class.new(dependency_formula)
      allow(dependency_formula).to receive_messages(latest_version_installed?: true, post_install_defined?: true)
      allow(child).to receive(:install) { (prefix/"new").mkpath }
      allow(child).to receive(:finish).and_call_original
      allow(child).to receive(:post_install).and_raise(Interrupt)
      allow(installer).to receive(:prepare_dependency).and_return([child, nil, nil])

      expect { installer.install_dependency(dependency) }.to raise_error(Interrupt)
      expect(dependency_formula.rack.glob("*/{old,new}")).to eq([prefix/"new"])
    end
  end

  shared_context "with conflicting formulae" do
    let(:test_formula) do
      formula "testball" do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/testball-0.1.tar.gz"
        conflicts_with "other"
      end
    end

    let(:conflicting_formula) do
      formula "other" do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/other-0.1.tar.gz"
        conflicts_with "testball"
      end
    end
    let(:self_conflicting_formula) do
      formula("terraform", tap: Tap.fetch("thirdparty", "selfconflict")) do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        conflicts_with "terraform"
      end
    end

    before { allow(Formulary).to receive(:factory).with("other").and_return(conflicting_formula) }
  end

  describe "#check_conflicts" do
    include_context "with conflicting formulae"

    it "routes a missing conflict for the current source build to Discussions" do
      allow(Formulary).to receive(:factory).with("other").and_raise(FormulaUnavailableError, "other")
      allow(Homebrew::EnvConfig).to receive(:developer?).and_return(false)
      allow(Homebrew::Diagnostic::Checks).to receive(:new)
        .and_return(instance_double(Homebrew::Diagnostic::Checks, build_error_checks: []))
      allow(OS).to receive(:third_party_homebrew).and_return(nil)
      installer = described_class.new(test_formula, build_from_source_formulae: [test_formula.full_name])

      expect { installer.check_conflicts }.to output(/problems specific to Tier 3/).to_stderr
    end

    context "when conflicting formula is installed but not linked" do
      before do
        linked_keg = instance_double(Pathname, exist?: false)
        opt_prefix = instance_double(Pathname, exist?: true)
        allow(conflicting_formula).to receive_messages(linked_keg:, opt_prefix:)
      end

      it "does not raise an error" do
        installer = described_class.new(test_formula, link_keg: true)
        expect { installer.check_conflicts }.not_to raise_error
      end
    end

    context "when conflicting formula is installed" do
      before do
        linked_keg = opt_prefix = instance_double(Pathname, exist?: true)
        allow(conflicting_formula).to receive_messages(linked_keg:, opt_prefix:)
      end

      it "raises an error if linking keg" do
        installer = described_class.new(test_formula, link_keg: true)
        expect { installer.check_conflicts }.to raise_error(FormulaConflictError)
      end

      it "does not raise an error with force set" do
        installer = described_class.new(test_formula, link_keg: true, force: true)
        expect { installer.check_conflicts }.not_to raise_error
      end

      it "does not raise an error with skip_link set" do
        installer = described_class.new(test_formula, link_keg: true, skip_link: true)
        expect { installer.check_conflicts }.not_to raise_error
      end

      it "does not raise an error if not linking keg" do
        allow(test_formula).to receive(:keg_only?).and_return(true)
        installer = described_class.new(test_formula, link_keg: false, installed_on_request: false)
        expect { installer.check_conflicts }.not_to raise_error
      end
    end

    it "ignores a conflict from a tap that is not installed" do
      untapped = Tap.fetch("homebrew-untapped", "conflicts")
      allow(Formulary).to receive(:factory).with("#{untapped}/other")
                                           .and_raise(TapFormulaUnavailableError.new(untapped, "other"))
      f = formula("homebrew-untapped-conflict") do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        conflicts_with "homebrew-untapped/conflicts/other"
      end

      expect { described_class.new(f).check_conflicts }.not_to output.to_stderr
    end

    it "ignores conflicts that name the formula being installed" do
      f = self_conflicting_formula

      expect(Formulary).not_to receive(:factory)

      described_class.new(f).check_conflicts
    ensure
      FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"thirdparty"
    end
  end

  describe "#check_conflicts when conflicting formula is untrusted", :trust_store do
    include_context "with conflicting formulae"

    let(:tap) { Tap.fetch("untrustedconflicts", "foo") }
    let(:conflicting_name) { "#{tap}/conflicting" }
    let(:conflicting_prefix) { HOMEBREW_CELLAR/"conflicting/1.0" }
    let(:test_formula) do
      name = conflicting_name
      formula "testball" do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/testball-0.1.tar.gz"
        conflicts_with name
      end
    end

    before do
      allow(Formulary).to receive(:factory).and_call_original
      tap.formula_dir.mkpath
      (tap.formula_dir/"conflicting.rb").write 'raise "untrusted formula evaluated"'
      tap.alias_dir.mkpath
      (tap.alias_dir/"conflicting-alias").make_symlink(tap.formula_dir/"conflicting.rb")
      (tap.path/"formula_renames.json").write JSON.generate("old-conflicting" => "conflicting")
    end

    after do
      FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"untrustedconflicts"
    end

    test_each(%w[
      conflicting
      untrustedconflicts/foo/conflicting
      untrustedconflicts/foo/conflicting-alias
      untrustedconflicts/foo/old-conflicting
    ]) do |name|
      context "when named #{name}" do
        let(:conflicting_name) { name }

        it "ignores an uninstalled conflict without evaluating its formula" do
          expect { described_class.new(test_formula).check_conflicts }.not_to raise_error
        end
      end

      context "when named #{name} and installed" do
        let(:conflicting_name) { name }

        before do
          (conflicting_prefix/".brew").mkpath
          (conflicting_prefix/".brew/conflicting.rb").write 'raise "installed formula evaluated"'
          (HOMEBREW_PREFIX/"opt").mkpath
          (HOMEBREW_PREFIX/"opt/conflicting").make_symlink(conflicting_prefix)
        end

        it "ignores an unlinked conflict without evaluating its formula" do
          expect { described_class.new(test_formula).check_conflicts }.not_to raise_error
        end

        it "rejects a linked conflict without evaluating its formula" do
          HOMEBREW_LINKED_KEGS.mkpath
          (HOMEBREW_LINKED_KEGS/"conflicting").make_symlink(conflicting_prefix)

          expect { described_class.new(test_formula).check_conflicts }.to raise_error(FormulaConflictError)
        end
      end
    end

    it "ignores an opt alias pointing to another linked formula" do
      other_prefix = HOMEBREW_CELLAR/"other/1.0"
      other_prefix.mkpath
      HOMEBREW_LINKED_KEGS.mkpath
      (HOMEBREW_LINKED_KEGS/"other").make_symlink(other_prefix)
      (HOMEBREW_PREFIX/"opt").mkpath
      (HOMEBREW_PREFIX/"opt/conflicting").make_symlink(other_prefix)

      expect { described_class.new(test_formula).check_conflicts }.not_to raise_error
    end

    it "ignores an unlinked conflict with a non-keg opt directory" do
      (HOMEBREW_PREFIX/"opt/conflicting").mkpath

      expect { described_class.new(test_formula).check_conflicts }.not_to raise_error
    end

    it "rejects a linked conflict when opt points to a different version" do
      conflicting_prefix.mkpath
      (HOMEBREW_CELLAR/"conflicting/2.0").mkpath
      HOMEBREW_LINKED_KEGS.mkpath
      (HOMEBREW_LINKED_KEGS/"conflicting").make_symlink(conflicting_prefix)
      (HOMEBREW_PREFIX/"opt").mkpath
      (HOMEBREW_PREFIX/"opt/conflicting").make_symlink(HOMEBREW_CELLAR/"conflicting/2.0")

      expect { described_class.new(test_formula).check_conflicts }.to raise_error(FormulaConflictError)
    end

    context "when the conflicting formula was renamed" do
      let(:conflicting_name) { "#{tap}/old-conflicting" }

      it "does not warn about a renamed conflict" do
        expect { described_class.new(test_formula).check_conflicts }.not_to output.to_stderr
      end
    end

    it "ignores an uninstalled conflict when only the requested formula is trusted" do
      (tap.formula_dir/"requested.rb").write <<~RUBY
        class Requested < Formula
          url "https://brew.sh/requested-1.0.tar.gz"
          conflicts_with "conflicting"
        end
      RUBY
      Homebrew::Trust.trust!(:formula, "#{tap}/requested")

      expect do
        described_class.new(Formulary.factory("#{tap}/requested")).check_conflicts
      end.not_to raise_error
    end
  end

  describe "#install_dependencies" do
    context "with outdated dependencies" do
      let!(:outdated) { formula("outdated-dependency", url: "foo-1.0") }

      let!(:uninstalled) { formula("uninstalled-dependency", url: "foo-1.0") }

      let(:deps) do
        [
          instance_double(Dependency, to_formula: outdated, name: outdated.name, to_s: outdated.name),
          instance_double(Dependency, to_formula: uninstalled, name: uninstalled.name, to_s: uninstalled.name),
        ]
      end

      let(:installer) { described_class.new(Testball.new) }

      before do
        allow(outdated).to receive_messages(any_version_installed?: true, outdated?: true)
        allow(uninstalled).to receive_messages(any_version_installed?: false, outdated?: false)
        deps

        allow(installer).to receive(:install_dependency)
        allow_any_instance_of(StringIO).to receive(:tty?).and_return(true)
      end

      it "marks only outdated dependencies as upgradable in the header" do
        allow(Homebrew::EnvConfig).to receive(:no_emoji?).and_return(true)

        expect { installer.install_dependencies(deps) }
          .to output(/outdated-dependency.*\(upgradable\).*and.*uninstalled-dependency[^(]*$/m).to_stdout
      end
    end

    context "with multiple dependencies" do
      let(:dep_a) { formula("dep-a", url: "foo-1.0") }

      let(:dep_b) { formula("dep-b", url: "foo-1.0") }

      let(:deps) do
        [
          instance_double(Dependency, to_formula: dep_a, name: dep_a.name, to_s: dep_a.name),
          instance_double(Dependency, to_formula: dep_b, name: dep_b.name, to_s: dep_b.name),
        ]
      end

      before do
        ENV["HOMEBREW_COLOR"] = "1"
        dep_a

        [dep_a, dep_b].each { |f| allow(f).to receive_messages(any_version_installed?: true, outdated?: true) }
        deps
      end

      it "uses the same weight for every dependency name" do
        installer = described_class.new(Testball.new)
        allow(installer).to receive(:install_dependency)
        allow_any_instance_of(StringIO).to receive(:tty?).and_return(true)

        expect { installer.install_dependencies(deps) }
          .to output(/:\e\[0m /).to_stdout
      end
    end

    context "with a single dependency" do
      let!(:deps) do
        dep = formula("single-dep", url: "foo-1.0")
        [instance_double(Dependency, to_formula: dep, name: dep.name, to_s: dep.name)]
      end

      it "shows the formula header after installing the dependency" do
        installer = described_class.new(Testball.new)
        allow(installer).to receive(:install_dependency)

        installer.install_dependencies(deps)

        expect(installer.show_header?).to be(true)
      end
    end

    context "without dependencies to install" do
      it "says so when only installing dependencies" do
        expect { described_class.new(Testball.new, only_deps: true).install_dependencies([]) }
          .to output("All dependencies for testball are satisfied.\n").to_stdout
      end
    end
  end

  describe "#expand_dependencies_for_formula" do
    def parent_dependency(name, dependency)
      parent = Dependency.new(name)
      formula = instance_double(Formula, deps: [dependency], name:, full_name: name)
      allow(parent).to receive_messages(satisfied?: false, to_formula: formula)
      parent
    end

    def expand_dependencies(name, first_parent, second_parent)
      f = formula(name, url: "foo-1.0")
      allow(f).to receive(:deps).and_return([first_parent, second_parent])

      installer = described_class.new(f)
      build_options = BuildOptions.new(Options.new, Options.new)
      allow(installer).to receive_messages(effective_build_options_for: build_options, install_bottle_for?: true)

      installer.expand_dependencies_for_formula(f)
    end

    def expand_shared_dependency(name, first, second)
      shared_formula = instance_double(Formula, deps: [], name: "shared", full_name: "shared")
      allow(first).to receive(:to_formula).and_return(shared_formula)
      allow(second).to receive(:to_formula).and_return(shared_formula)
      expand_dependencies(name, parent_dependency("first-parent", first), parent_dependency("second-parent", second))
    end

    context "with equal dependencies" do
      let(:shared_dep) { Dependency.new("shared") }

      let(:repeated_shared_dep) { Dependency.new("shared") }

      it "checks equal dependency satisfaction once per expansion", :aggregate_failures do
        expect(shared_dep).to receive(:satisfied?).once.and_return(false)
        expect(repeated_shared_dep).not_to receive(:satisfied?)
        deps = expand_shared_dependency("homebrew-expand-dependencies-cache", shared_dep, repeated_shared_dep)
        expect(deps.map(&:name)).to eq(%w[shared first-parent second-parent])
      end
    end

    context "with different macOS version bounds" do
      let(:first_dep) { UsesFromMacOSDependency.new("shared", [], bounds: { since: :ventura }) }

      let(:second_dep) { UsesFromMacOSDependency.new("shared", [], bounds: { since: :sonoma }) }

      it "checks uses_from_macos dependencies with different bounds separately", :aggregate_failures do
        expect(first_dep).to receive(:satisfied?).once.and_return(false)
        expect(second_dep).to receive(:satisfied?).once.and_return(false)
        deps = expand_shared_dependency("homebrew-expand-uses-from-macos-dependencies-cache", first_dep, second_dep)
        expect(deps.map(&:name)).to eq(%w[shared first-parent second-parent])
      end
    end
  end

  shared_context "with an ABI-compatible outdated build dependency" do
    let(:build_dep) { Dependency.new("homebrew-compatible-build-dependency", [:build]) }
    let(:runtime_dep_formula) do
      formula "homebrew-build-dependency-runtime-dependency" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
    end
    let(:f) do
      formula "homebrew-keep-compatible-build-dependency" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
    end
    def build_bottle? = false
    let(:build_from_source_formulae) { [] }
    sig { returns(FormulaInstaller) }
    let(:installer) { described_class.new(f, build_bottle: build_bottle?, build_from_source_formulae:) }

    before do
      build_dep_formula = formula build_dep.name do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
      keg = instance_double(Keg, runtime_dependencies: [{ "full_name" => runtime_dep_formula.full_name }])
      allow(build_dep_formula).to receive_messages(
        compatibility_version: 1,
        deps:                  [Dependency.new(runtime_dep_formula.name)],
        any_installed_keg:     keg,
      )
      stub_formula_loader(build_dep_formula)
      stub_formula_loader(runtime_dep_formula)
      allow(build_dep).to receive(:satisfied?).and_return(false)
      allow(build_dep).to receive(:satisfied?).with(minimum_compatibility_version: 1).and_return(true)
      allow(installer).to receive_messages(effective_build_options_for: BuildOptions.new(Options.new, Options.new),
                                           install_bottle_for?:         false)
    end
  end

  shared_context "with a compatible dependency only reached through one that is upgraded" do
    let(:build_dep) { super() }
    let(:f) { super() }
    let(:runtime_dep_formula) { super() }
    let(:nested_dep) { Dependency.new("homebrew-nested-compatible-dependency") }
    let(:nested_dep_runtime_dependencies) { [] }

    before do
      nested_dep_formula = formula nested_dep.name do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
      allow(nested_dep_formula).to receive_messages(
        compatibility_version: 1,
        any_installed_keg:     instance_double(Keg, runtime_dependencies: nested_dep_runtime_dependencies),
      )
      stub_formula_loader(nested_dep_formula)
      allow(nested_dep).to receive(:satisfied?).and_return(false)
      allow(nested_dep).to receive(:satisfied?).with(minimum_compatibility_version: 1).and_return(true)
      allow(build_dep.to_formula).to receive(:deps).and_return([nested_dep])
      allow(f).to receive(:deps).and_return([build_dep, Dependency.new(runtime_dep_formula.name)])
    end
  end

  describe "#expand_dependencies_for_formula when upgrading ruby with compatible but outdated dependencies" do
    include_context "with an ABI-compatible outdated build dependency"

    let(:build_dep) { Dependency.new("rust", [:build]) }
    let(:runtime_dep_formula) do
      formula "ca-certificates" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
    end
    let(:f) do
      formula "ruby" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
    end
    let(:ca_certificates_source) { {} }
    let(:has_headers) { false }

    before do
      llvm = formula "llvm" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
      stub_formula_loader(llvm)
      allow(build_dep.to_formula).to receive(:deps).and_return([Dependency.new(llvm.name)])
      headers = instance_double(Pathname, exist?: has_headers)
      keg = instance_double(Keg)
      allow(keg).to receive(:join).with("include").and_return(headers)
      allow(runtime_dep_formula).to receive(:any_installed_keg).and_return(keg)
      allow(runtime_dep_formula).to receive(:bottle_tag?).with(:all).and_return(true)
      allow(Tab).to receive(:for_formula).with(runtime_dep_formula)
                                         .and_return(instance_double(Tab, source: ca_certificates_source))
      allow(f).to receive(:deps).and_return([build_dep, Dependency.new(runtime_dep_formula.name)])
    end

    it "only upgrades ca-certificates" do
      expect(installer.expand_dependencies_for_formula(f).map(&:name)).to eq(["ca-certificates"])
    end

    it "only upgrades ca-certificates without a ca-certificates keg" do
      allow(runtime_dep_formula).to receive(:any_installed_keg).and_return(nil)

      expect(installer.expand_dependencies_for_formula(f).map(&:name)).to eq(["ca-certificates"])
    end

    it "only upgrades ca-certificates with an older ca-certificates keg that has headers" do
      allow(runtime_dep_formula).to receive(:any_installed_keg).and_call_original
      (runtime_dep_formula.rack/"2026-10-20/include").mkpath
      (runtime_dep_formula.rack/"2026-11-05").mkpath

      expect(installer.expand_dependencies_for_formula(f).map(&:name)).to eq(["ca-certificates"])
    end

    context "with a compatibility_version in the ca-certificates install receipt" do
      let(:ca_certificates_source) { { "versions" => { "compatibility_version" => 1 } } }

      it "also upgrades rust and llvm" do
        expect(installer.expand_dependencies_for_formula(f).map(&:name)).to include("rust", "llvm")
      end
    end

    context "with the header-only eigen in place of ca-certificates" do
      let(:runtime_dep_formula) do
        formula "eigen" do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
        end
      end
      let(:has_headers) { true }

      it "also upgrades rust and llvm" do
        expect(installer.expand_dependencies_for_formula(f).map(&:name)).to include("rust", "llvm")
      end
    end

    context "with python@3.14, which has no `:all` bottle, in place of ca-certificates" do
      let(:runtime_dep_formula) do
        formula "python@3.14" do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
        end
      end

      before { allow(runtime_dep_formula).to receive_messages(bottled?: true, bottle_tag?: false) }

      it "also upgrades rust and llvm" do
        expect(installer.expand_dependencies_for_formula(f).map(&:name)).to include("rust", "llvm")
      end
    end
  end

  describe "#expand_dependencies_for_formula with a compatible outdated build dependency" do
    include_context "with an ABI-compatible outdated build dependency"

    it "keeps it and the dependencies it was built against" do
      allow(f).to receive(:deps).and_return([build_dep])

      expect(installer.expand_dependencies_for_formula(f)).to be_empty
    end

    it "upgrades it if a dependency it was built against is upgraded" do
      allow(f).to receive(:deps).and_return([build_dep, Dependency.new(runtime_dep_formula.name)])

      expect(installer.expand_dependencies_for_formula(f).map(&:name)).to include(build_dep.name)
    end

    it "upgrades it if it was built against the formula being installed" do
      keg = instance_double(Keg, runtime_dependencies: [{ "full_name" => f.full_name }])
      allow(build_dep.to_formula).to receive_messages(any_installed_keg: keg, deps: [])
      allow(f).to receive(:deps).and_return([build_dep])

      expect(installer.expand_dependencies_for_formula(f).map(&:name)).to eq([build_dep.name])
    end

    context "if one is upgraded" do
      let(:other_build_dep) { Dependency.new("homebrew-other-compatible-build-dependency", [:build]) }

      before do
        other_build_dep_formula = formula other_build_dep.name do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
        end
        allow(other_build_dep_formula).to receive_messages(
          compatibility_version: 1,
          any_installed_keg:     instance_double(Keg, runtime_dependencies: []),
        )
        stub_formula_loader(other_build_dep_formula)
        allow(other_build_dep).to receive(:satisfied?).and_return(false)
      end

      it "keeps other compatible build dependencies" do
        allow(other_build_dep).to receive(:satisfied?).with(minimum_compatibility_version: 1).and_return(true)
        allow(f).to receive(:deps).and_return([build_dep, other_build_dep, Dependency.new(runtime_dep_formula.name)])

        expect(installer.expand_dependencies_for_formula(f).map(&:name)).not_to include(other_build_dep.name)
      end
    end

    context "with a compatible dependency only reached through one that is upgraded" do
      include_context "with a compatible dependency only reached through one that is upgraded"

      it "keeps it" do
        expect(installer.expand_dependencies_for_formula(f).map(&:name)).not_to include(nested_dep.name)
      end
    end

    context "when an indirect compatible dependency was built against a dependency being upgraded" do
      include_context "with a compatible dependency only reached through one that is upgraded"

      let(:nested_dep_runtime_dependencies) { [{ "full_name" => runtime_dep_formula.full_name }] }

      it "upgrades it" do
        expect(installer.expand_dependencies_for_formula(f).map(&:name)).to include(nested_dep.name)
      end
    end

    context "with optional dependencies selected through installer options" do
      let(:build_dep) { Dependency.new("homebrew-compatible-build-dependency", [:build, :optional]) }

      before do
        options = Options.create(["--with-#{build_dep.name}", "--with-#{runtime_dep_formula.name}"])
        allow(installer).to receive(:effective_build_options_for).and_return(BuildOptions.new(options, options))
        allow(f).to receive(:deps).and_return([build_dep, Dependency.new(runtime_dep_formula.name, [:optional])])
      end

      it "upgrades it if a dependency it was built against is upgraded" do
        expect(installer.expand_dependencies_for_formula(f).map(&:name)).to include(build_dep.name)
      end
    end

    it "upgrades it with a different compatibility_version" do
      allow(build_dep).to receive(:satisfied?).with(minimum_compatibility_version: 1).and_return(false)
      allow(f).to receive(:deps).and_return([build_dep])

      expect(installer.expand_dependencies_for_formula(f).map(&:name)).to include(build_dep.name)
    end

    it "upgrades it if its install receipt has no runtime dependencies" do
      keg = instance_double(Keg, runtime_dependencies: nil)
      allow(build_dep.to_formula).to receive(:any_installed_keg).and_return(keg)
      allow(f).to receive(:deps).and_return([build_dep])

      expect(installer.expand_dependencies_for_formula(f).map(&:name)).to include(build_dep.name)
    end

    context "with an outdated runtime dependency with a matching compatibility_version" do
      let(:runtime_dep) { Dependency.new(build_dep.name) }

      before do
        allow(runtime_dep).to receive(:satisfied?).and_return(false)
        allow(runtime_dep).to receive(:satisfied?).with(minimum_compatibility_version: 1).and_return(true)
        allow(runtime_dep_formula).to receive(:opt_prefix).and_return(instance_double(Pathname, exist?: true))
        allow(f).to receive(:deps).and_return([runtime_dep])
      end

      it "keeps it" do
        expect(installer.expand_dependencies_for_formula(f).map(&:name)).not_to include(runtime_dep.name)
      end

      it "upgrades it if its current formula needs a dependency that isn't installed" do
        allow(runtime_dep_formula).to receive(:opt_prefix).and_return(instance_double(Pathname, exist?: false))

        expect(installer.expand_dependencies_for_formula(f).map(&:name)).to include(runtime_dep.name)
      end

      it "upgrades it when pouring a bottle" do
        allow(installer).to receive(:install_bottle_for?).and_return(true)

        expect(installer.expand_dependencies_for_formula(f).map(&:name)).to include(runtime_dep.name)
      end
    end

    context "when building a bottle" do
      def build_bottle? = true

      before { allow(f).to receive(:deps).and_return([build_dep]) }

      it "upgrades it" do
        expect(installer.expand_dependencies_for_formula(f).map(&:name)).to include(build_dep.name)
      end

      it "upgrades the dependencies it was built against" do
        expect(installer.expand_dependencies_for_formula(f).map(&:name)).to include(runtime_dep_formula.name)
      end
    end

    context "when building a bottle with --build-from-source" do
      def build_bottle? = true
      let(:build_from_source_formulae) { [f.full_name] }

      it "upgrades it" do
        allow(f).to receive(:deps).and_return([build_dep])

        expect(installer.expand_dependencies_for_formula(f).map(&:name)).to include(build_dep.name)
      end
    end
  end

  describe "linking a local versioned bottle without a tap", :no_api do
    subject(:installer) { described_class.new(local_formula, installed_on_request: true) }

    let(:local_formula) do
      formula "foo@1", path: HOMEBREW_CELLAR/"foo@1/1.0/.brew/foo@1.rb" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        keg_only :versioned_formula
      end
    end

    it "links on first install when there are no installed siblings" do
      expect(installer.link_keg).to be true
    end

    it "does not link when another version is installed only in the Cellar" do
      write_test_file(HOMEBREW_CELLAR/"foo@2/2.0/INSTALL_RECEIPT.json", Tab.empty.to_json)
      expect(installer.link_keg).to be false
    end
  end

  describe "versioned keg-only linking defaults" do
    let(:base_name) { "homebrew-versioned-formula" }
    let(:formula_name) { "#{base_name}@1.0" }
    let(:keg_only_formula) do
      formula formula_name do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        keg_only :versioned_formula
      end
    end

    before do
      allow(keg_only_formula).to receive_messages(any_version_installed?:  false,
                                                  link_overwrite_formulae: [])
    end

    it "does not link by default when it is not installed on request" do
      fi = described_class.new(keg_only_formula)

      expect(fi.link_keg).to be false
    end

    it "links by default when no sibling variants are installed" do
      fi = described_class.new(keg_only_formula, installed_on_request: true)

      expect(fi.link_keg).to be true
    end

    it "does not link by default when any version is already installed" do
      allow(keg_only_formula).to receive(:any_version_installed?).and_return(true)

      fi = described_class.new(keg_only_formula)

      expect(fi.link_keg).to be false
    end

    it "links when explicitly requested" do
      allow(keg_only_formula).to receive(:any_version_installed?).and_return(true)

      fi = described_class.new(keg_only_formula, link_keg: true)

      expect(fi.link_keg).to be true
    end

    context "when another @-versioned formula is installed" do
      let(:other_version) do
        formula "#{base_name}@2.0" do
          T.bind(self, T.class_of(Formula))
          url "foo-2.0"
          keg_only :versioned_formula
        end
      end

      it "does not link by default" do
        allow(other_version).to receive(:any_version_installed?).and_return(true)
        allow(keg_only_formula).to receive(:link_overwrite_formulae).and_return([other_version])

        fi = described_class.new(keg_only_formula)

        expect(fi.link_keg).to be false
      end
    end

    context "when the unversioned sibling is installed" do
      let(:unversioned_formula) do
        formula base_name do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
        end
      end

      it "does not link by default" do
        allow(unversioned_formula).to receive(:any_version_installed?).and_return(true)
        allow(keg_only_formula).to receive(:link_overwrite_formulae).and_return([unversioned_formula])

        fi = described_class.new(keg_only_formula)

        expect(fi.link_keg).to be false
      end
    end

    context "when the unversioned sibling is keg-only" do
      let(:unversioned_formula) do
        formula base_name do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          keg_only "some reason"
        end
      end

      it "does not link by default" do
        allow(keg_only_formula).to receive(:link_overwrite_formulae).and_return([unversioned_formula])

        fi = described_class.new(keg_only_formula)

        expect(fi.link_keg).to be false
      end

      it "does not link by default when it is installed on request" do
        allow(unversioned_formula).to receive(:any_version_installed?).and_return(false)
        allow(keg_only_formula).to receive(:link_overwrite_formulae).and_return([unversioned_formula])

        fi = described_class.new(keg_only_formula, installed_on_request: true)

        expect(fi.link_keg).to be false
      end
    end

    context "when the -full variant is installed" do
      let(:full_variant) do
        formula "#{base_name}-full" do
          T.bind(self, T.class_of(Formula))
          url "foo-full-1.0"
          keg_only :versioned_formula
        end
      end

      it "does not link by default" do
        allow(full_variant).to receive(:any_version_installed?).and_return(true)
        allow(keg_only_formula).to receive(:link_overwrite_formulae).and_return([full_variant])

        fi = described_class.new(keg_only_formula)

        expect(fi.link_keg).to be false
      end
    end

    context "when the non-full variant is installed" do
      let!(:full_formula) do
        formula "#{base_name}-full" do
          T.bind(self, T.class_of(Formula))
          url "foo-full-1.0"
          keg_only :versioned_formula
        end
      end

      before do
        non_full_variant = formula base_name do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          keg_only :versioned_formula
        end
        allow(non_full_variant).to receive(:any_version_installed?).and_return(true)
        allow(full_formula).to receive_messages(any_version_installed?:  false,
                                                link_overwrite_formulae: [non_full_variant])
      end

      it "does not link by default" do
        fi = described_class.new(full_formula)

        expect(fi.link_keg).to be false
      end
    end
  end

  describe "#check_install_sanity with a pinned compatible outdated build dependency" do
    include_context "with an ABI-compatible outdated build dependency"

    it "does not require unpinning it" do
      allow(build_dep.to_formula).to receive(:pinned?).and_return(true)
      allow(f).to receive(:deps).and_return([build_dep])

      expect { installer.check_install_sanity }.not_to raise_error
    end
  end

  describe "#install_dependencies after the build dependency in front of a pinned dependency was upgraded" do
    include_context "with an ABI-compatible outdated build dependency"

    it "requires unpinning the pinned dependency" do
      allow(runtime_dep_formula).to receive(:pinned?).and_return(true)
      allow(f).to receive(:deps).and_return([build_dep])
      allow(installer).to receive(:install_dependency)
      installer.check_install_sanity
      allow(build_dep).to receive(:satisfied?).and_return(true)

      expect { installer.install_dependencies(installer.compute_dependencies(use_cache: false)) }
        .to raise_error(CannotInstallFormulaError, /brew unpin #{runtime_dep_formula.name}/)
    end
  end

  describe "#link" do
    let(:versioned_formula) do
      formula "homebrew-versioned-formula@1.0" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        keg_only :versioned_formula
      end
    end
    let(:other_version) do
      formula "homebrew-versioned-formula" do
        T.bind(self, T.class_of(Formula))
        url "foo-2.0"
        keg_only :versioned_formula
      end
    end
    let(:keg) do
      instance_double(Keg, linked?: false)
    end

    before do
      allow(Formula).to receive(:clear_cache)
      allow(versioned_formula).to receive_messages(link_overwrite_formulae: [other_version],
                                                   any_version_installed?:  false)
      allow(other_version).to receive(:any_version_installed?).and_return(true)
    end

    context "when default linking is disabled by an installed sibling" do
      let(:installer) { described_class.new(versioned_formula) }

      it "only optlinks", :aggregate_failures do
        expect(installer.link_keg).to be false
        expect(Homebrew::Unlink).not_to receive(:unlink_link_overwrite_formulae)
        expect(keg).to receive(:optlink).with(verbose: false, overwrite: false)
        expect(keg).not_to receive(:link)

        installer.link(keg)
      end
    end

    context "when explicitly requested" do
      let(:installer) { described_class.new(versioned_formula, link_keg: true) }

      let(:unlink_link_overwrite_formulae_call) do
        receive(:unlink_link_overwrite_formulae)
          .with(versioned_formula, locked_formulae: [other_version], verbose: false)
          .ordered
      end

      before { allow(described_class).to receive(:locked).and_return([other_version]) }

      it "unlinks siblings before linking", :aggregate_failures do
        expect(installer.link_keg).to be true
        expect(Homebrew::Unlink).to unlink_link_overwrite_formulae_call
        expect(keg).to receive(:link).with(verbose: false, overwrite: false).ordered

        installer.link(keg)
      end
    end

    context "with a pinned sibling" do
      let(:installer) { described_class.new(versioned_formula, link_keg: true) }
      let(:caveats) { instance_double(Caveats, pinned_sibling_text: "pinned sibling text\n") }

      before do
        allow(other_version).to receive(:pinned?).and_return(true)
        allow(other_version).to receive(:linked?).and_return(true, false)
        allow(Homebrew::Unlink).to receive(:unlink_link_overwrite_formulae)
        allow(keg).to receive(:link)
        allow(Caveats).to receive(:new).with(other_version).and_return(caveats)
      end

      it "warns when linking unlinks it" do
        expect { installer.link(keg) }.to output("Warning: pinned sibling text\n").to_stderr
      end

      it "does not warn when it is unpinned" do
        allow(other_version).to receive(:pinned?).and_return(false)

        expect { installer.link(keg) }.not_to output.to_stderr
      end

      it "does not warn when it was not linked" do
        allow(other_version).to receive(:linked?).and_return(false)

        expect { installer.link(keg) }.not_to output.to_stderr
      end

      it "does not warn when it stays linked" do
        allow(other_version).to receive(:linked?).and_return(true)

        expect { installer.link(keg) }.not_to output.to_stderr
      end

      it "does not warn when its commands are not shadowed" do
        allow(caveats).to receive(:pinned_sibling_text).and_return(nil)

        expect { installer.link(keg) }.not_to output.to_stderr
      end
    end

    shared_context "with a linked sibling" do
      let(:versioned_formula) { super() }
      let(:other_version) { super() }
      let(:keg) { Keg.new(versioned_formula.prefix) }

      before do
        [versioned_formula, other_version].each do |formula|
          formula.bin.mkpath
          (formula.bin/"foo").write("foo")
        end
        Keg.new(other_version.prefix).link
      end

      after { [versioned_formula, other_version].each(&:unlock) }
    end

    context "with a linked sibling" do
      include_context "with a linked sibling"

      it "rejects a sibling lock not held by the installer" do
        [versioned_formula, other_version].each(&:lock)
        allow(described_class).to receive(:locked).and_return([versioned_formula])

        expect do
          described_class.new(versioned_formula, link_keg: true).link(keg)
        end.to raise_error(OperationInProgressError)
      end
    end

    context "with a linked sibling and a partially acquired lock" do
      include_context "with a linked sibling"

      let(:installer_class) { Class.new(described_class) }

      before do
        dependency = Dependency.new(other_version.name)
        allow(dependency).to receive(:to_formula).and_return(other_version)
        allow(versioned_formula).to receive(:recursive_dependencies).and_return([dependency])
      end

      def installer
        installer_class.new(versioned_formula, link_keg: true)
      end

      around do |example|
        FormulaLock.new("homebrew-versioned-formula").with_lock { example.run }
      end

      it "releases the partial lock after a failed install", :aggregate_failures do
        expect { installer.install }.to raise_error(OperationInProgressError)
        expect(installer_class.locked).to be_empty
        expect { FormulaLock.new(versioned_formula.name).with_lock { nil } }.not_to raise_error
      end

      it "leaves the sibling linked after a subsequent link attempt", :aggregate_failures do
        expect { installer.install }.to raise_error(OperationInProgressError)
        expect { installer.link(keg) }.to raise_error(OperationInProgressError)
        expect(other_version).to be_linked
      end
    end

    context "with a linked sibling without releasing its installer lock" do
      include_context "with a linked sibling"

      before do
        [versioned_formula, other_version].each(&:lock)
        allow(described_class).to receive(:locked).and_return([versioned_formula, other_version])

        described_class.new(versioned_formula, link_keg: true).link(keg)
      end

      it "unlinks the sibling", :aggregate_failures do
        expect(other_version).not_to be_linked
        expect(keg).to be_linked
        expect do
          FormulaLock.new(other_version.name).with_lock { raise "Installer lock was released" }
        end.to raise_error(OperationInProgressError)
      end
    end
  end

  describe "#link_manual_command_warning" do
    let(:base_name) { "homebrew-versioned-formula" }
    let(:formula_name) { "#{base_name}@1.0" }
    let(:keg_only_formula) do
      formula formula_name do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        keg_only :versioned_formula
      end
    end

    it "explains why a versioned formula was installed but not linked" do
      unversioned_formula = formula base_name do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
      allow(unversioned_formula).to receive_messages(any_version_installed?: true, linked?: true)
      allow(keg_only_formula).to receive_messages(any_version_installed?: false, linked?: false,
                                                  link_overwrite_formulae: [unversioned_formula])

      installer = described_class.new(keg_only_formula, installed_on_request: true)

      expect(installer.link_manual_command_warning).to eq <<~EOS
        #{formula_name} was installed but not linked because #{base_name} is already linked.
        To link this version, run:
          brew link #{formula_name}
      EOS
    end
  end

  describe "#check_installation_already_attempted" do
    it "rejects a queued formula already attempted through a different formula class" do
      formula = Testball.new
      installer = described_class.new(formula)
      described_class.fetched << Class.new(Testball).new
      installer.enqueue_fetch
      described_class.attempted << described_class.new(formula).formula

      expect { installer.check_installation_already_attempted }
        .to raise_error(FormulaInstallationAlreadyAttemptedError)
    end

    it "rejects an already attempted formula of the same class" do
      described_class.attempted << Testball.new

      expect { described_class.new(Testball.new).check_installation_already_attempted }
        .to raise_error(FormulaInstallationAlreadyAttemptedError)
    end

    it "allows a formula with the same name from a different tap" do
      described_class.attempted << Testball.new(tap: Tap.fetch("user/first"))
      installer = described_class.new(Testball.new(tap: Tap.fetch("user/second")))

      expect { installer.check_installation_already_attempted }.not_to raise_error
    end

    it "allows a different spec of an already attempted formula" do
      stable_formula = formula do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/testball-1.0.tar.gz"
        head "https://brew.sh/testball.git"
      end
      described_class.attempted << stable_formula
      installer = described_class.new(stable_formula.class.new(stable_formula.name, stable_formula.path, :head))

      expect { installer.check_installation_already_attempted }.not_to raise_error
    end
  end

  describe "#check_install_sanity" do
    context "when pouring a bottle" do
      let(:f) { TestballBottle.new }

      before do
        (f.prefix("0.0")/"bin").mkpath
        tab = Tab.empty
        tab.tabfile = f.prefix("0.0")/AbstractTab::FILENAME
        tab.runtime_dependencies = [{ "full_name" => "removed-dependency" }]
        tab.write
      end

      it "ignores removed dependencies from an installed version" do
        installer = described_class.new(f)
        allow(installer).to receive(:pour_bottle?).and_return(true)

        expect { installer.check_install_sanity }.not_to raise_error
      end
    end

    context "with a pinned dependency" do
      let(:dependency) do
        formula("current-dependency", url: "https://brew.sh/current-dependency-1.0.tar.gz")
      end

      let(:f) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/testball-1.0.tar.gz"
          depends_on "current-dependency"
        end
      end

      before do
        stub_formula_loader dependency
        allow(dependency).to receive(:pinned?).and_return(true)

        (f.prefix("0.0")/"bin").mkpath
        tab = Tab.empty
        tab.tabfile = f.prefix("0.0")/AbstractTab::FILENAME
        tab.runtime_dependencies = []
        tab.write
      end

      it "checks current dependencies when the installed bottle had none" do
        installer = described_class.new(f)
        allow(installer).to receive(:pour_bottle?).and_return(true)

        expect { installer.check_install_sanity }
          .to raise_error(CannotInstallFormulaError, /brew unpin current-dependency/)
      end
    end

    it "rejects forcing a bottle for a formula without one" do
      installer = described_class.new(Testball.new, force_bottle: true)

      expect { installer.check_install_sanity }
        .to raise_error(CannotInstallFormulaError, "`--force-bottle` passed but testball has no bottle!")
    end

    context "with a dependency built for another CPU architecture" do
      let(:f) do
        formula("homebrew-foreign-arch-dependent") do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          depends_on "homebrew-foreign-arch-dependency"
        end
      end

      before do
        dependency = formula("homebrew-foreign-arch-dependency", url: "foo-1.0")
        stub_formula_loader dependency
        dependency.prefix.mkpath
        tab = Tab.empty
        tab.tabfile = dependency.prefix/AbstractTab::FILENAME
        tab.arch = "vax"
        tab.write
      end

      it "refuses to install against it" do
        expect { described_class.new(f).check_install_sanity }.to raise_error(CannotInstallFormulaError, <<~EOS)
          homebrew-foreign-arch-dependent dependencies not built for the #{Hardware::CPU.arch} CPU architecture:
            homebrew-foreign-arch-dependency was built for vax
        EOS
      end
    end

    it "does not assign a support tier when a bottle is unavailable" do
      installer = described_class.new(Testball.new, ignore_deps: true)
      allow(Homebrew).to receive(:default_prefix?).and_return(true)
      allow(installer.formula).to receive(:tap).and_return(CoreTap.instance)
      allow(installer).to receive_messages(pour_bottle?: false, fresh_install?: true)

      expect { installer.check_install_sanity }.to raise_error(CannotInstallFormulaError, <<~EOS)
        testball: no bottle available!
        If no compatible bottle is available, you can try to install from source with:
          brew install --build-from-source testball
      EOS
    end

    it "reports a formula's frozen reason for not pouring its bottle" do
      unpourable = formula("unpourable", url: "https://brew.sh/unpourable-1.0.tar.gz") do
        T.bind(self, T.class_of(Formula))
        pour_bottle? do
          reason "The bottle needs a frozen reason."
          satisfy { false }
        end
      end
      allow(Homebrew).to receive(:default_prefix?).and_return(true)

      expect { described_class.new(unpourable, ignore_deps: true).check_install_sanity }
        .to raise_error(CannotInstallFormulaError, /^unpourable: the bottle needs a frozen reason\.$/)
    end

    context "without a bottle" do
      let!(:installer) { described_class.new(Testball.new, installed_on_request: true, ignore_deps: true) }

      before do
        allow(Homebrew).to receive(:default_prefix?).and_return(true)
        allow(Homebrew::EnvConfig).to receive(:developer?).and_return(false)
        allow(Hardware::CPU).to receive(:arm?).and_return(true)
      end

      it "allows reinstalling an explicitly requested formula" do
        allow(installer.formula).to receive_messages(tap: CoreTap.instance, any_version_installed?: true)
        allow(installer).to receive(:pour_bottle?).and_return(false)

        expect { installer.check_install_sanity }.not_to raise_error
      end
    end

    context "with a direct cyclic dependency" do
      let(:dep_name) { "homebrew-test-cyclic" }

      before do
        ENV["HOMEBREW_DEVELOPER"] = "1"

        dep_path = CoreTap.instance.new_formula_path(dep_name)
        dep_path.write <<~RUBY
          class #{Formulary.class_s(dep_name)} < Formula
            url "foo"
            version "0.1"
            depends_on "#{dep_name}"
          end
        RUBY
      end

      it "raises an error" do
        f = Formulary.factory(dep_name)

        fi = described_class.new(f)

        expect { fi.check_install_sanity }.to raise_error(CannotInstallFormulaError)
      end
    end

    context "with an indirect cyclic dependency" do
      let(:formula1_name) { "homebrew-test-formula1" }

      let(:formula1) { Formulary.factory(formula1_name) }

      before do
        ENV["HOMEBREW_DEVELOPER"] = "1"

        formula2_name = "homebrew-test-formula2"
        formula1_path = CoreTap.instance.new_formula_path(formula1_name)
        formula1_path.write <<~RUBY
          class #{Formulary.class_s(formula1_name)} < Formula
            url "foo"
            version "0.1"
            depends_on "#{formula2_name}"
          end
        RUBY
        formula1

        formula2_path = CoreTap.instance.new_formula_path(formula2_name)
        formula2_path.write <<~RUBY
          class #{Formulary.class_s(formula2_name)} < Formula
            url "foo"
            version "0.1"
            depends_on "#{formula1_name}"
          end
        RUBY
      end

      it "raises an error" do
        fi = described_class.new(formula1)

        expect { fi.check_install_sanity }.to raise_error(CannotInstallFormulaError)
      end
    end

    context "with a dependency in the core tap" do
      let(:dep_name) { "homebrew-test-dependency" }

      let(:dependency) { Formulary.factory(dep_name) }

      let(:dependent) do
        name = dependency.name.to_s
        formula do
          T.bind(self, T.class_of(Formula))
          url "foo"
          version "0.5"
          depends_on name
        end
      end

      let(:dependency_keg) { Keg.new(dependency.prefix("0.1")) }

      before do
        dep_path = CoreTap.instance.new_formula_path(dep_name)
        dep_path.write <<~RUBY
          class #{Formulary.class_s(dep_name)} < Formula
            url "foo"
            version "0.2"
          end
        RUBY

        (dependency.prefix("0.1")/"bin"/"a").mkpath
        HOMEBREW_PINNED_KEGS.mkpath
        FileUtils.ln_s dependency.prefix("0.1"), HOMEBREW_PINNED_KEGS/dep_name
        dependency_keg.link
      end

      it "raises on pinned dependency", :aggregate_failures do
        expect(dependency_keg).to be_linked
        expect(dependency).to be_pinned

        expect { described_class.new(dependent).check_install_sanity }.to raise_error(CannotInstallFormulaError)
      end
    end
  end

  describe "#check_install_sanity with a pinned outdated dependency that the bottle was built with" do
    let(:installer) do
      dependency = formula "current-dependency" do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/current-dependency-2.0.tar.gz"
      end
      stub_formula_loader dependency
      allow(dependency).to receive(:pinned?).and_return(true)
      (dependency.prefix("1.0")/"bin").mkpath
      Keg.new(dependency.prefix("1.0")).optlink
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/testball-1.0.tar.gz"
        depends_on "current-dependency"
      end
      described_class.new(f)
    end

    before do
      runtime_dependency = { "full_name" => "current-dependency", "version" => "1.0", "revision" => "0" }
      bottle = instance_double(Bottle, tab_attributes: { "runtime_dependencies" => [runtime_dependency] },
                                       tag:            Utils::Bottles.tag)
      allow(installer).to receive_messages(pour_bottle?: true, api_bottle: bottle)
    end

    it "does not require unpinning it" do
      installer.determine_bottle_tab_attributes

      expect { installer.check_install_sanity }.not_to raise_error
    end

    context "with an implicit dependency planned before reading the bottle" do
      before do
        allow(installer.formula).to receive(:deps).and_return([Dependency.new("current-dependency", [:implicit])])
        allow(installer).to receive_messages(prelude_fetch: nil, fetch_bottle_tab: nil, fetch_dependencies: nil)
        ENV["HOMEBREW_DOWNLOAD_CONCURRENCY"] = "1"
      end

      it "does not install it" do
        installer.compute_dependencies

        expect(installer).not_to receive(:install_dependency)

        installer.prelude
      end
    end
  end

  describe "#forbidden_license_check" do
    context "with a forbidden license" do
      let(:f_name) { "homebrew-forbidden-license" }

      before do
        ENV["HOMEBREW_FORBIDDEN_LICENSES"] = "AGPL-3.0"

        f_path = CoreTap.instance.new_formula_path(f_name)
        f_path.write <<~RUBY
          class #{Formulary.class_s(f_name)} < Formula
            url "foo"
            version "0.1"
            license "AGPL-3.0"
          end
        RUBY
      end

      it "rejects the formula" do
        f = Formulary.factory(f_name)
        fi = described_class.new(f)

        expect { fi.forbidden_license_check }
          .to raise_error(CannotInstallFormulaError, /#{f_name}'s licenses are all forbidden/)
      end
    end

    context "with forbidden licence contact details" do
      let(:owner) { "your dog" }

      let(:contact) { "Woof loudly to get this unblocked." }

      let(:f_name) { "homebrew-forbidden-license" }

      before do
        ENV["HOMEBREW_FORBIDDEN_LICENSES"] = "AGPL-3.0"
        ENV["HOMEBREW_FORBIDDEN_OWNER"] = owner
        ENV["HOMEBREW_FORBIDDEN_OWNER_CONTACT"] = contact

        f_path = CoreTap.instance.new_formula_path(f_name)
        f_path.write <<~RUBY
          class #{Formulary.class_s(f_name)} < Formula
            url "foo"
            version "0.1"
            license "AGPL-3.0"
          end
        RUBY
      end

      it "includes the contact instructions" do
        installer = described_class.new(Formulary.factory(f_name))
        expect do
          installer.forbidden_license_check
        end.to raise_error(CannotInstallFormulaError, /#{owner}.+\n#{contact}/m)
      end
    end

    context "with a dependency with a forbidden license" do
      let(:dep_name) { "homebrew-forbidden-dependency-license" }

      let(:f_name) { "homebrew-forbidden-dependent-license" }

      before do
        ENV["HOMEBREW_FORBIDDEN_LICENSES"] = "GPL-3.0"

        dep_path = CoreTap.instance.new_formula_path(dep_name)
        dep_path.write <<~RUBY
          class #{Formulary.class_s(dep_name)} < Formula
            url "foo"
            version "0.1"
            license "GPL-3.0"
          end
        RUBY

        f_path = CoreTap.instance.new_formula_path(f_name)
        f_path.write <<~RUBY
          class #{Formulary.class_s(f_name)} < Formula
            url "foo"
            version "0.1"
            depends_on "#{dep_name}"
          end
        RUBY
      end

      it "raises an error" do
        f = Formulary.factory(f_name)
        fi = described_class.new(f)

        expect { fi.forbidden_license_check }
          .to raise_error(CannotInstallFormulaError, /dependency on #{dep_name} where all/)
      end
    end

    context "with a forbidden symbol license" do
      let(:f_name) { "homebrew-forbidden-license" }

      before do
        ENV["HOMEBREW_FORBIDDEN_LICENSES"] = "public_domain"

        f_path = CoreTap.instance.new_formula_path(f_name)
        f_path.write <<~RUBY
          class #{Formulary.class_s(f_name)} < Formula
            url "foo"
            version "0.1"
            license :public_domain
          end
        RUBY
      end

      it "rejects the formula" do
        f = Formulary.factory(f_name)
        fi = described_class.new(f)

        expect { fi.forbidden_license_check }
          .to raise_error(CannotInstallFormulaError, /#{f_name}'s licenses are all forbidden/)
      end
    end

    context "with an invalid licence identifier" do
      before { ENV["HOMEBREW_FORBIDDEN_LICENSES"] = "Not-A-Real-Licence" }

      it "warns that the licence will not be forbidden" do
        expect { described_class.new(Testball.new).forbidden_license_check }
          .to output(/`\$HOMEBREW_FORBIDDEN_LICENSES` contains invalid license identifiers: Not-A-Real-Licence$/)
          .to_stderr
      end
    end
  end

  describe "#forbidden_tap_check" do
    subject(:homebrew_forbidden) { Tap.fetch("homebrew/forbidden") }

    before do
      allow(Tap).to receive_messages(allowed_taps: [allowed_third_party.name], forbidden_taps: forbidden_taps_set)
      allow(Homebrew::Trust).to receive(:trusted_tap?).and_return(true)
    end

    let(:allowed_third_party) { Tap.fetch("nothomebrew/allowed") }

    let(:disallowed_third_party) { Tap.fetch("nothomebrew/notallowed") }

    let(:forbidden_taps_set) { [homebrew_forbidden.name] }

    context "with a forbidden tap" do
      let!(:f_tap) { homebrew_forbidden }

      let(:f_path) { homebrew_forbidden.new_formula_path(f_name) }

      def f_name = "homebrew-forbidden-tap"

      before do
        f_path.parent.mkpath
        f_path.write <<~RUBY
          class #{Formulary.class_s(f_name)} < Formula
            url "foo"
            version "0.1"
          end
        RUBY
      end

      after { FileUtils.rm_r(f_path.parent.parent) }

      it "rejects the formula" do
        f = Formulary.factory("#{f_tap}/#{f_name}")
        fi = described_class.new(f)

        expect { fi.forbidden_tap_check }.to raise_error(CannotInstallFormulaError, /has the tap #{f_tap}/)
      end

      it "includes the owner's contact instructions" do
        ENV["HOMEBREW_FORBIDDEN_OWNER_CONTACT"] = "Ask the platform team."
        fi = described_class.new(Formulary.factory("#{f_tap}/#{f_name}"))

        expect { fi.forbidden_tap_check }
          .to raise_error(CannotInstallFormulaError, /`\$HOMEBREW_FORBIDDEN_TAPS`\.\nAsk the platform team\.\z/)
      end
    end

    context "with a third-party tap outside the allowlist" do
      let!(:f_tap) { disallowed_third_party }

      let(:f_path) { disallowed_third_party.new_formula_path(f_name) }

      def f_name = "homebrew-not-allowed-tap"

      before do
        f_path.parent.mkpath
        f_path.write <<~RUBY
          class #{Formulary.class_s(f_name)} < Formula
            url "foo"
            version "0.1"
          end
        RUBY
      end

      after { FileUtils.rm_r(f_path.parent.parent.parent) }

      it "rejects the formula" do
        f = Formulary.factory("#{f_tap}/#{f_name}")
        fi = described_class.new(f)

        expect { fi.forbidden_tap_check }.to raise_error(CannotInstallFormulaError, /has the tap #{f_tap}/)
      end

      it "explains both restrictions when the tap is also forbidden" do
        allow(Tap).to receive(:forbidden_taps).and_return([f_tap.name])
        f = Formulary.factory("#{f_tap}/#{f_name}")

        expect { described_class.new(f).forbidden_tap_check }
          .to raise_error(CannotInstallFormulaError, <<~EOS.chomp)
            The installation of #{f_tap}/#{f_name} has the tap #{f_tap}
            but this tap was not allowed by you in `$HOMEBREW_ALLOWED_TAPS` and
            was forbidden by you in `$HOMEBREW_FORBIDDEN_TAPS`.
          EOS
      end
    end

    context "with an allowed tap" do
      let!(:f_tap) { allowed_third_party }

      let(:f_path) { allowed_third_party.new_formula_path(f_name) }

      def f_name = "homebrew-allowed-tap"

      before do
        f_path.parent.mkpath
        f_path.write <<~RUBY
          class #{Formulary.class_s(f_name)} < Formula
            url "foo"
            version "0.1"
          end
        RUBY
      end

      after { FileUtils.rm_r(f_path.parent.parent.parent) }

      it "accepts the formula" do
        f = Formulary.factory("#{f_tap}/#{f_name}")
        fi = described_class.new(f)

        expect { fi.forbidden_tap_check }.not_to raise_error
      end
    end

    context "with a dependency from a forbidden tap" do
      let!(:dep_tap) { homebrew_forbidden }

      let(:dep_path) { homebrew_forbidden.new_formula_path(dep_name) }

      def dep_name = "homebrew-forbidden-dependency-tap"

      def f_name = "homebrew-forbidden-dependent-tap"

      before do
        dep_path.parent.mkpath
        dep_path.write <<~RUBY
          class #{Formulary.class_s(dep_name)} < Formula
            url "foo"
            version "0.1"
          end
        RUBY

        f_path = CoreTap.instance.new_formula_path(f_name)
        f_path.write <<~RUBY
          class #{Formulary.class_s(f_name)} < Formula
            url "foo"
            version "0.1"
            depends_on "#{dep_name}"
          end
        RUBY
      end

      after { FileUtils.rm_r(dep_path.parent.parent) }

      it "raises an error" do
        f = Formulary.factory(f_name)
        fi = described_class.new(f)

        expect { fi.forbidden_tap_check }.to raise_error(CannotInstallFormulaError, /from the #{dep_tap} tap but/)
      end

      it "explains the restriction" do
        f = Formulary.factory(f_name)

        expect { described_class.new(f).forbidden_tap_check }
          .to raise_error(CannotInstallFormulaError, <<~EOS.chomp)
            The installation of #{f_name} has a dependency #{dep_tap}/#{dep_name}
            from the #{dep_tap} tap but this tap was forbidden by you in `$HOMEBREW_FORBIDDEN_TAPS`.
          EOS
      end
    end
  end

  describe "#forbidden_formula_check" do
    context "with a forbidden formula" do
      let(:f_name) { "homebrew-forbidden-formula" }

      let(:installer) do
        ENV["HOMEBREW_FORBIDDEN_FORMULAE"] = f_name
        f_path = CoreTap.instance.new_formula_path(f_name)
        f_path.write <<~RUBY
          class #{Formulary.class_s(f_name)} < Formula
            url "foo"
            version "0.1"
          end
        RUBY
        described_class.new(Formulary.factory(f_name))
      end

      it "rejects the formula" do
        expect do
          installer.forbidden_formula_check
        end.to raise_error(CannotInstallFormulaError, /#{f_name} was forbidden/)
      end

      it "includes the owner's contact instructions" do
        installer
        ENV["HOMEBREW_FORBIDDEN_OWNER_CONTACT"] = "Ask the platform team."

        expect { installer.forbidden_formula_check }
          .to raise_error(CannotInstallFormulaError, /`\$HOMEBREW_FORBIDDEN_FORMULAE`\.\nAsk the platform team\.\n\z/)
      end
    end

    context "with a tapped formula forbidden by its full name" do
      let(:installer) do
        tapped_formula = formula("homebrew-forbidden-tapped", tap: Tap.fetch("homebrew/forbidden"), url: "foo-1.0")
        ENV["HOMEBREW_FORBIDDEN_FORMULAE"] = tapped_formula.full_name
        described_class.new(tapped_formula)
      end

      it "rejects the formula" do
        expect { installer.forbidden_formula_check(formula_only: true) }.to raise_error(
          CannotInstallFormulaError,
          %r{The installation of homebrew/forbidden/homebrew-forbidden-tapped was forbidden},
        )
      end
    end

    context "with a tapped dependency and an unrelated forbidden formula" do
      let(:installer) do
        ENV["HOMEBREW_FORBIDDEN_FORMULAE"] = "homebrew-unrelated-formula"
        dependency = formula("homebrew-allowed-dependency", tap: Tap.fetch("homebrew/forbidden"), url: "foo-1.0")
        stub_formula_loader dependency
        dependent = formula("homebrew-allowed-dependent") do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          depends_on "homebrew/forbidden/homebrew-allowed-dependency"
        end
        described_class.new(dependent)
      end

      it "accepts the formula" do
        expect { installer.forbidden_formula_check }.not_to raise_error
      end
    end

    context "with a forbidden dependency" do
      let(:dep_name) { "homebrew-forbidden-dependency-formula" }

      let(:installer) do
        ENV["HOMEBREW_FORBIDDEN_FORMULAE"] = dep_name
        dep_path = CoreTap.instance.new_formula_path(dep_name)
        dep_path.write <<~RUBY
          class #{Formulary.class_s(dep_name)} < Formula
            url "foo"
            version "0.1"
          end
        RUBY

        f_name = "homebrew-forbidden-dependent-formula"
        f_path = CoreTap.instance.new_formula_path(f_name)
        f_path.write <<~RUBY
          class #{Formulary.class_s(f_name)} < Formula
            url "foo"
            version "0.1"
            depends_on "#{dep_name}"
          end
        RUBY
        described_class.new(Formulary.factory(f_name))
      end

      it "rejects the dependent formula" do
        expect { installer.forbidden_formula_check }
          .to raise_error(CannotInstallFormulaError, /#{dep_name} formula was forbidden/)
      end
    end

    context "with a tapped dependency forbidden by its short name" do
      let(:dep_name) { "homebrew-forbidden-tapped-dependency-formula" }
      let(:dep_path) { Tap.fetch("homebrew/forbidden").new_formula_path(dep_name) }

      let(:installer) do
        ENV["HOMEBREW_FORBIDDEN_FORMULAE"] = dep_name
        dep_path.parent.mkpath
        dep_path.write <<~RUBY
          class #{Formulary.class_s(dep_name)} < Formula
            url "foo"
            version "0.1"
          end
        RUBY

        f_name = "homebrew-forbidden-tapped-dependent-formula"
        f_path = CoreTap.instance.new_formula_path(f_name)
        f_path.write <<~RUBY
          class #{Formulary.class_s(f_name)} < Formula
            url "foo"
            version "0.1"
            depends_on "homebrew/forbidden/#{dep_name}"
          end
        RUBY
        described_class.new(Formulary.factory(f_name))
      end

      after { FileUtils.rm_r(dep_path.parent.parent) }

      it "rejects the dependent formula" do
        expect { installer.forbidden_formula_check }
          .to raise_error(CannotInstallFormulaError, /but the #{dep_name} formula was forbidden/)
      end
    end
  end

  describe "#prelude_fetch" do
    shared_context "with an API-loaded bottled formula" do
      let(:deno_formula) do
        formula("deno", url: "https://brew.sh/deno-2.7.11.tar.gz")
      end

      let(:formula_struct) do
        Homebrew::API::FormulaStruct.from_hash(
          "bottle_checksums"     => [
            {
              cellar:                  :any_skip_relocation,
              Utils::Bottles.tag.to_sym => "d7b9f4e8bf83608b71fe958a99f19f2e5e68bb2582965d32e41759c24f1aef97",
            },
          ],
          "bottle_present"       => true,
          "desc"                 => "deno",
          "homepage"             => "https://brew.sh",
          "license"              => "MIT",
          "ruby_source_checksum" => "abc123",
          "stable_present"       => true,
          "stable_version"       => "2.7.11",
        )
      end

      let(:installer) do
        installer = described_class.new(deno_formula, ignore_deps: true)
        installer.download_queue = instance_double(Homebrew::DownloadQueue)
        installer
      end

      before do
        allow(deno_formula).to receive_messages(
          bottle_tag?:               true,
          core_formula?:             true,
          loaded_from_internal_api?: true,
          pour_bottle?:              true,
        )
        allow(Homebrew::API::Internal).to receive(:formula_struct).with("deno").and_return(formula_struct)
      end
    end

    context "with an API-loaded bottled formula" do
      include_context "with an API-loaded bottled formula"

      it "associates an API bottle with its formula" do
        expect(installer.api_bottle&.resource&.owner).to eq(deno_formula)
      end

      it "enqueues only the bottle manifest when fetching metadata" do
        expect(installer.download_queue).to receive(:enqueue).with(an_instance_of(Resource::BottleManifest))

        installer.prelude_fetch(metadata_only: true)
      end

      it "enqueues the bottle without repeating metadata work after a metadata-only run", :aggregate_failures do
        expect(installer.download_queue).to receive(:enqueue).with(an_instance_of(Resource::BottleManifest)).once

        installer.prelude_fetch(metadata_only: true)

        expect(installer.download_queue).to receive(:enqueue)
          .with(an_instance_of(Bottle), check_attestation: false, stage: true)

        installer.prelude_fetch
      end
    end

    context "with an API-loaded bottled formula and API bottle metadata" do
      include_context "with an API-loaded bottled formula"

      let(:enqueue_call) do
        receive(:enqueue)
          .with(an_instance_of(Bottle), check_attestation: false, stage: true)
      end

      it "enqueues the manifest and bottle", :aggregate_failures do
        expect(deno_formula).not_to receive(:bottle_for_tag)
        expect(deno_formula).not_to receive(:bottle)
        expect(installer.download_queue).to receive(:enqueue).with(an_instance_of(Resource::BottleManifest))
        expect(installer.download_queue).to enqueue_call

        installer.prelude_fetch
      end
    end

    describe "source downloads" do
      let(:f) { formula("homebrew-prelude-fetch-once", url: "https://brew.sh/prelude-fetch-once-0.1.tar.gz") }

      let(:fi) { described_class.new(f, ignore_deps: true) }

      before do
        allow(f).to receive(:loaded_from_api?).and_return(true)

        fi.download_queue = instance_double(Homebrew::DownloadQueue)
      end

      it "does not repeat the prelude work" do
        expect(Homebrew::API::Formula)
          .to receive(:source_download).with(f, download_queue: fi.download_queue, enqueue: true).once

        fi.prelude_fetch
        fi.prelude_fetch
      end
    end

    context "with a forbidden formula tap" do
      let(:homebrew_forbidden) { Tap.fetch("homebrew/forbidden") }

      let(:f_name) { "homebrew-forbidden-fail-fast-tap" }

      let(:f_path) { homebrew_forbidden.new_formula_path(f_name) }

      before do
        allow(Tap).to receive_messages(allowed_taps: [], forbidden_taps: [homebrew_forbidden.name])

        f_path.parent.mkpath
        f_path.write <<~RUBY
          class #{Formulary.class_s(f_name)} < Formula
            url "foo"
            version "0.1"
          end
        RUBY
      end

      after { FileUtils.rm_r(f_path.parent.parent) }

      it "raises before fetching the source from the API", :aggregate_failures do
        f = Formulary.factory("#{homebrew_forbidden}/#{f_name}")
        allow(f).to receive(:loaded_from_api?).and_return(true)
        fi = described_class.new(f)

        expect(Homebrew::API::Formula).not_to receive(:source_download)

        expect { fi.prelude_fetch }.to raise_error(CannotInstallFormulaError, /has the tap #{homebrew_forbidden}/)
      end
    end

    context "with a forbidden formula" do
      let(:fi) do
        ENV["HOMEBREW_FORBIDDEN_FORMULAE"] = f_name = "homebrew-forbidden-fail-fast-formula"
        f_path = CoreTap.instance.new_formula_path(f_name)
        f_path.write <<~RUBY
          class #{Formulary.class_s(f_name)} < Formula
            url "foo"
            version "0.1"
          end
        RUBY

        f = Formulary.factory(f_name)
        allow(f).to receive(:loaded_from_api?).and_return(true)
        described_class.new(f)
      end

      it "raises before fetching the source from the API", :aggregate_failures do
        expect(Homebrew::API::Formula).not_to receive(:source_download)

        expect { fi.prelude_fetch }.to raise_error(CannotInstallFormulaError, /was forbidden/)
      end
    end

    context "with a deprecated formula" do
      let(:deprecated_formula) do
        formula("homebrew-deprecated-formula") do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          deprecate! date: "2020-01-01", because: :unmaintained
        end
      end

      it "warns and carries on" do
        expect { described_class.new(deprecated_formula, ignore_deps: true).prelude_fetch }
          .to output(/homebrew-deprecated-formula has been deprecated because it is not maintained upstream/)
          .to_stderr
      end
    end

    context "with a disabled formula" do
      let(:disabled_formula) do
        formula("homebrew-disabled-formula") do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          disable! date: "2020-01-01", because: :unmaintained
        end
      end

      it "refuses to install it" do
        expect { described_class.new(disabled_formula, ignore_deps: true).prelude_fetch }
          .to raise_error(CannotInstallFormulaError, /has been disabled because it is not maintained upstream/)
      end

      it "only warns when forced" do
        expect { described_class.new(disabled_formula, ignore_deps: true, force: true).prelude_fetch }
          .to output(/homebrew-disabled-formula has been disabled because it is not maintained upstream/)
          .to_stderr
      end
    end

    context "with an implicit dependency resolved before the prelude" do
      let(:dependency_formula) { formula("homebrew-implicit-dependency", url: "foo-1.0") }

      let(:installer) do
        f = formula("homebrew-implicit-dependent", url: "foo-1.0")
        allow(f).to receive(:deps).and_return([Dependency.new(dependency_formula.name, [:implicit])])
        installer = described_class.new(f)
        installer.download_queue = instance_double(Homebrew::DownloadQueue, enqueue: nil)
        installer
      end

      before do
        stub_formula_loader dependency_formula
        installer.compute_dependencies
      end

      it "enqueues the dependency's download", :aggregate_failures do
        expect(installer.download_queue).to receive(:enqueue)
          .with(dependency_formula.resource, check_attestation: false)

        installer.prelude_fetch(metadata_only: true)

        expect(described_class.fetched).to include(dependency_formula)
      end
    end
  end

  specify "install fails with BuildError when a system() call fails", :uses_sandbox do
    ENV["HOMEBREW_TEST_NO_EXIT_CLEANUP"] = "1"
    ENV["FAILBALL_BUILD_ERROR"] = "1"

    expect do
      temporary_install(Failball.new)
    end.to raise_error(BuildError)
  end

  specify "install fails with a RuntimeError when #install raises", :uses_sandbox do
    ENV["HOMEBREW_TEST_NO_EXIT_CLEANUP"] = "1"

    expect do
      temporary_install(Failball.new)
    end.to raise_error(RuntimeError)
  end

  describe "#caveats" do
    subject(:formula_installer) { described_class.new(Testball.new) }

    context "without printing them inline" do
      let(:test_formula) { Testball.new }

      let!(:installer) { described_class.new(test_formula, installed_on_request: true) }

      let(:caveats) do
        instance_double(
          Caveats,
          caveats:               "Add testball to your PATH",
          completions_and_elisp: [],
          empty?:                false,
        )
      end

      it "records caveats", :aggregate_failures do
        allow(Caveats).to receive(:new).with(test_formula).and_return(caveats)
        expect(Homebrew.messages).to receive(:record_caveats).with(test_formula.name, caveats)

        expect { installer.caveats }.not_to output.to_stdout
      end
    end

    context "if HOMEBREW_DEVELOPER is set", :uses_sandbox do
      before do
        ENV["HOMEBREW_DEVELOPER"] = "1"
        with_env(HOMEBREW_NO_INSTALL_FROM_API: "1") do
          formula_installer.fetch
          formula_installer.install
        end
      end

      it "shows audit problems" do
        expect(formula_installer).to receive(:audit_installed).and_call_original
        formula_installer.caveats
      end
    end
  end

  describe "#install_service", :aggregate_failures do
    test_each([["without", false], ["with", true]]) do |condition, timed|
      context "with service files in the opt prefix" do
        let(:formula) { Testball.new }

        let(:service) { Homebrew::Service.new(formula) }

        let(:paths) do
          {
            launchd_service_path: "sh.brew.testball.plist",
            systemd_service_path: "sh.brew.testball.service",
          }
        end

        let(:files) { paths.transform_keys { |method| formula.public_send(method) } }

        before do
          formula.opt_prefix.mkpath
          paths[:systemd_timer_path] = "sh.brew.testball.timer" if timed

          files

          allow(formula).to receive_messages(service?: true, service:)
          allow(service).to receive_messages(timed?: timed, command?: true, to_plist: "plist",
                                             to_systemd_unit: "unit", to_systemd_timer: "timer")
        end

        it "checks the service settings #{condition} a timer" do
          expect(formula).to receive(:service?).and_return(true)
          expect(formula).to receive(:service).at_least(:once).and_return(service)
          expect(service).to receive(:timed?).and_return(timed)
          expect(service).to receive(:command?).and_return(true)
          described_class.new(formula).install_service
        end

        it "renders the service definitions #{condition} a timer" do
          expect(service).to receive(:to_plist).and_return("plist")
          expect(service).to receive(:to_systemd_unit).and_return("unit")
          expect(service).to receive(:to_systemd_timer).and_return("timer") if timed
          described_class.new(formula).install_service
        end

        it "installs service files #{condition} a timer" do
          paths.each_key { |method| expect(formula).to receive(method).and_call_original }
          expect { described_class.new(formula).install_service }
            .not_to output(/Error: Failed to install service files/).to_stderr
          files.each { |path, basename| expect(path).to have_attributes(basename: Pathname(basename), exist?: true) }
        end
      end
    end

    context "without a definition" do
      let(:test_formula) { Testball.new }

      let!(:path) { test_formula.launchd_service_path }

      before { test_formula.opt_prefix.mkpath }

      it "returns early", :aggregate_failures do
        expect(test_formula).to receive(:service?).and_return(nil)
        expect(test_formula).not_to receive(:launchd_service_path)

        installer = described_class.new(test_formula)
        expect { installer.install_service }.not_to output(/Error: Failed to install service files/).to_stderr

        expect(path).not_to exist
      end
    end

    context "with a definition that cannot be rendered" do
      let(:test_formula) { Testball.new }

      before do
        service = Homebrew::Service.new(test_formula)
        allow(test_formula).to receive_messages(service?: true, service:)
        allow(service).to receive(:command?).and_raise("invalid service definition")
      end

      it "reports the failure without stopping the installation" do
        expect { described_class.new(test_formula).install_service }
          .to output(a_string_starting_with("Error: Failed to install service files\n")).to_stderr
          .and output(a_string_starting_with("invalid service definition\n")).to_stdout
      end
    end
  end

  describe "#fix_dynamic_linkage" do
    it "skips kegs with nothing to fix" do
      installer = described_class.new(Testball.new)
      keg = instance_double(Keg)
      allow(installer).to receive(:fix_dynamic_linkage?).with(keg).and_return(false)
      allow(Sandbox).to receive(:isolate_operation?).and_return(false)
      expect(keg).not_to receive(:fix_dynamic_linkage)

      installer.fix_dynamic_linkage(keg)
    end

    it "reports a failure without stopping the installation", :aggregate_failures do
      installer = described_class.new(Testball.new)
      keg = instance_double(Keg, absolute_symlinks?: true)
      allow(keg).to receive(:fix_dynamic_linkage).and_raise("unreadable binary")

      expect { installer.fix_dynamic_linkage(keg) }
        .to output(a_string_starting_with("Error: Failed to fix install linkage\n")).to_stderr
        .and output(/\Aunreadable binary\nThe formula built, but you may encounter issues/).to_stdout
      expect(installer.show_summary_heading?).to be(true)
    end
  end

  describe "#build_options_for_reporting" do
    it "records whether a bottle build used developer mode" do
      formula = Testball.new
      installer = described_class.new(formula, build_bottle: true, build_from_source_formulae: [formula.full_name])
      ENV.delete("HOMEBREW_DEVELOPER")

      expect { ENV["HOMEBREW_DEVELOPER"] = "1" }
        .to change { installer.build_options_for_reporting.include?("HOMEBREW_DEVELOPER=1") }.from(false).to(true)
    end
  end

  describe "#build" do
    context "with a build subprocess failure before installation" do
      let(:test_formula) { Testball.new }

      let!(:installer) do
        described_class.new(test_formula, build_from_source_formulae: [test_formula.full_name], cc: "clang")
      end

      it "records source build options", :aggregate_failures do
        error = BuildError.new(test_formula, "make", [], {})
        allow(Sandbox).to receive(:run_or_fork).and_raise(error)

        expect { installer.build }.to raise_error(BuildError)
        expect(test_formula.logged_build_options).to include("--build-from-source", "--cc=clang")
        expect(error.build_flags).to eq(test_formula.logged_build_options)
      end
    end

    context "with write access to the formula variable directory" do
      let(:test_formula) { Testball.new }

      let(:installer) { described_class.new(test_formula) }

      before do
        skip "Sandbox not available." unless Sandbox.available?
        skip "Nested sandboxing is not supported." if Sandbox.nested_sandbox?
        sandbox = Sandbox.new
        allow(Sandbox).to receive_messages(new: sandbox, use_for?: true)
        test_formula.var.mkpath
        HOMEBREW_TEMP_CELLAR.mkpath
        allow(installer).to receive(:build_args).and_return([
          "/bin/sh", "-c", 'printf allowed > "$1/allowed"; printf planted > "$2/planted" 2>/dev/null; exit 0',
          "sandbox-fixture", test_formula.var, HOMEBREW_TEMP_CELLAR
        ])
        allow(test_formula).to receive_messages(logs: mktmpdir, update_head_version: nil, prefix: mktmpdir,
                                                network_access_allowed?: true)
        allow(Keg).to receive(:new).and_return(instance_double(Keg, empty_installation?: false))
      end

      it "denies build writes to the temporary Cellar after granting the formula's var", :needs_macos do
        installer.build
        written = [(test_formula.var/"allowed").exist?, (HOMEBREW_TEMP_CELLAR/"planted").exist?]
        FileUtils.rm_rf([test_formula.var/"allowed", HOMEBREW_TEMP_CELLAR])
        expect(written).to eq([true, false])
      end
    end

    context "with a formula loaded from the API" do
      let(:test_formula) { Testball.new }

      let(:source_formula) { Testball.new }

      let(:installer) { described_class.new(test_formula) }

      before do
        allow(test_formula).to receive(:loaded_from_api?).and_return(true)
        allow(source_formula).to receive(:loaded_from_api?).and_return(false)
        # Stub out the actual build subprocess since we only care about the guard
        allow(installer).to receive(:build_argv).and_return([])
        allow(Sandbox).to receive(:run_or_fork)
        allow(source_formula).to receive_messages(logs: mktmpdir, update_head_version: nil, prefix: mktmpdir,
                                                  network_access_allowed?: true)
        allow(Keg).to receive(:new).and_return(instance_double(Keg, empty_installation?: false))
      end

      it "attempts source download when formula is loaded from API", :aggregate_failures do
        expect(Homebrew::API::Formula).to receive(:source_download_formula)
          .with(test_formula)
          .and_return(source_formula)
        installer.build
        expect(installer.formula).to eq(source_formula)
      end
    end

    context "with an offline build sandbox" do
      let(:test_formula) { fetch_formula("offline-build") }

      let(:installer) { described_class.new(test_formula) }

      let(:sandbox) { instance_double(Sandbox).as_null_object }

      let(:staging_directories) { [] }

      before do
        allow(test_formula).to receive(:logs).and_return(mktmpdir)
        allow(Sandbox).to receive_messages(new: sandbox, use_for?: true)

        allow(installer).to receive(:run_fetch)
        allow(sandbox).to receive(:run) do
          staging_path = Pathname(ENV.fetch("HOMEBREW_BUILD_STAGING_PATH"))
          staging_directories << staging_path.directory?
          FileUtils.rm_r(staging_path)
          (test_formula.prefix/"bin").mkpath
          (test_formula.prefix/"bin/foo").write ""
        end
      end

      it "sets up an offline sandbox in order", :aggregate_failures do
        expect(sandbox).to receive(:allow_write_system_temp).ordered
        expect(sandbox).to receive(:deny_all_network).ordered
        expect(sandbox).to receive(:protect_homebrew_state).ordered
        installer.build
      end

      it "keeps the cache read-only", :aggregate_failures do
        expect(sandbox).not_to receive(:allow_write_temp_and_cache)
        expect(sandbox).not_to receive(:allow_write_path).with(HOMEBREW_CACHE)
        installer.build
      end

      it "builds offline in the fetch phase's staging directory when fetch is defined", :aggregate_failures do
        expect(installer).to receive(:run_fetch).with(staging_path: be_a_directory)
        expect(sandbox).to receive(:run)
        installer.build
        expect(staging_directories).to eq([true])
      end
    end

    context "when source download fails for a formula loaded from the API" do
      let(:test_formula) { Testball.new }

      before { allow(test_formula).to receive(:loaded_from_api?).and_return(true) }

      it "raises an error", :aggregate_failures do
        expect(Homebrew::API::Formula).to receive(:source_download_formula)
          .with(test_formula)
          .and_raise(CannotInstallFormulaError, "source code not found")

        expect { described_class.new(test_formula).build }
          .to raise_error(CannotInstallFormulaError, /source code not found/)
      end
    end

    context "with a local formula file" do
      let(:formula_path) { mktmpdir/"homebrew-local-formula.rb" }

      let(:test_formula) do
        formula("homebrew-local-formula", path: formula_path) do
          T.bind(self, T.class_of(Formula))
          url "foo"
          version "1.0"
        end
      end

      let(:installer) { described_class.new(test_formula) }

      let(:sandbox) { instance_double(Sandbox) }

      before do
        FileUtils.touch formula_path

        installer

        sandbox

        allow(installer).to receive(:build_argv).and_return([])
        allow(Sandbox).to receive_messages(available?: true, avoid_nested_sandboxing?: false, new: sandbox)
        allow(sandbox).to receive_messages(allow_read_if_exists: nil,
                                           allow_write_temp_and_cache: nil, allow_write_log: nil, allow_cvs: nil,
                                           allow_fossil: nil,
                                           allow_write_xcode: nil, allow_write_cellar: nil, deny_read_home: nil,
                                           protect_homebrew_state: nil, run: nil)
        allow(test_formula).to receive_messages(logs: mktmpdir, update_head_version: nil, prefix: mktmpdir,
                                                network_access_allowed?: true)
        allow(Keg).to receive(:new).and_return(instance_double(Keg, empty_installation?: false))
      end

      it "exposes local formula and trust paths to the sandbox", :aggregate_failures do
        expect(sandbox).to receive(:allow_read_if_exists).with(path: formula_path).ordered
        expect(sandbox).to receive(:allow_read_if_exists).with(path: Homebrew::Trust.trust_file).ordered

        installer.build
      end
    end

    context "with an interactive build" do
      let(:test_formula) { formula("homebrew-interactive-build", url: "foo-1.0") }

      let(:sandbox) { instance_double(Sandbox).as_null_object }

      before do
        (test_formula.prefix/"bin").mkpath
        FileUtils.touch test_formula.prefix/"bin/homebrew-interactive-build"
        allow(Sandbox).to receive_messages(new: sandbox, use_for?: true)
      end

      it "lets the build shell write to the home directory", :aggregate_failures do
        expect(sandbox).to receive(:allow_write_path).with(Dir.home)
        expect(sandbox).not_to receive(:deny_read_home)

        described_class.new(test_formula, interactive: true).build
      end
    end
  end

  describe "#include_test?" do
    it "is true only when the formula's test dependencies were requested", :aggregate_failures do
      formula = Testball.new

      expect(described_class.new(formula, include_test_formulae: [formula.full_name]).include_test?).to be(true)
      expect(described_class.new(formula).include_test?).to be(false)
    end
  end

  describe "#sanitized_argv_options" do
    it "builds from source when debug symbols are requested" do
      installer = described_class.new(Testball.new, debug_symbols: true)

      expect(installer.sanitized_argv_options).to include("--debug-symbols", "--build-from-source")
    end

    it "passes on the requested build environment" do
      expect(described_class.new(Testball.new, env: "super").sanitized_argv_options).to include("--env=super")
    end

    it "uses the standard build environment for formulae that need it" do
      std_formula = formula("homebrew-std-env") do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        env :std
      end

      expect(described_class.new(std_formula).sanitized_argv_options).to include("--env=std")
    end
  end

  describe "#pour_bottle? with a bottle the formula declines to pour" do
    let(:installer) do
      unpourable_formula = formula("homebrew-unpourable-bottle") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/unpourable-bottle-1.0.tar.gz"

        bottle do
          sha256 cellar: :any_skip_relocation,
                 Utils::Bottles.tag.to_sym => "d7b9f4e8bf83608b71fe958a99f19f2e5e68bb2582965d32e41759c24f1aef97"
        end

        pour_bottle? do
          reason(+"The bottle needs a shorter prefix.")
          satisfy { false }
        end
      end
      described_class.new(unpourable_formula, ignore_deps: true)
    end

    it "explains why the formula is built from source" do
      expect { installer.pour_bottle?(output_warning: true) }.to output(<<~EOS).to_stderr
        Warning: Building homebrew-unpourable-bottle from source:
          The bottle needs a shorter prefix.
      EOS
    end

    it "refuses to build a core formula from source in the default prefix" do
      allow(Homebrew).to receive(:default_prefix?).and_return(true)
      allow(installer.formula).to receive(:tap).and_return(CoreTap.instance)

      expect { installer.check_install_sanity }.to raise_error(CannotInstallFormulaError, <<~EOS)
        homebrew-unpourable-bottle: the bottle needs a shorter prefix.
        If no compatible bottle is available, you can try to install from source with:
          brew install --build-from-source homebrew-unpourable-bottle
      EOS
    end
  end

  describe "#compute_dependencies with requirements" do
    let(:f) do
      satisfied = Class.new(Requirement)
      unsatisfied = stub_const("UnsatisfiedTestRequirement", Class.new(Requirement))
      unsatisfied.fatal true
      unsatisfied.satisfy false
      formula("homebrew-requirements") do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        depends_on satisfied
        depends_on unsatisfied
      end
    end

    it "only keeps the requirements that are not satisfied" do
      requirements = described_class.new(f).expand_requirements

      expect(requirements.transform_values { |reqs| reqs.map(&:name) }).to eq({ f => ["unsatisfiedtest"] })
    end

    it "ignores the formula's own requirements when only installing its dependencies" do
      expect(described_class.new(f, only_deps: true).expand_requirements).to be_empty
    end

    it "prints unsatisfied requirements and stops for a fatal one" do
      expect { described_class.new(f).compute_dependencies }
        .to raise_error(UnsatisfiedRequirements)
        .and output("homebrew-requirements: UnsatisfiedTestRequirement unsatisfied!\n").to_stderr
    end
  end

  describe "#verified_dependency_installers with an unavailable dependency" do
    it "is empty" do
      f = formula("homebrew-unavailable-dependent") do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        depends_on "homebrew-unavailable-dependency"
      end

      expect(described_class.new(f).verified_dependency_installers).to eq([])
    end
  end

  describe "#install" do
    before do
      allow(Homebrew::Install).to receive(:perform_build_from_source_checks)
      allow(DevelopmentTools).to receive(:installed?).and_return(true)
    end

    it "warns when a more recent version than the one being installed is available" do
      newer = formula("homebrew-older-version", url: "foo-2.0")
      allow(Formulary).to receive(:factory).with("homebrew-older-version", force_bottle: false).and_return(newer)
      installer = described_class.new(formula("homebrew-older-version", url: "foo-1.0"),
                                      ignore_deps: true, only_deps: true)

      expect { installer.install }
        .to output("Warning: homebrew-older-version 2.0 is available and more recent than version 1.0.\n").to_stderr
    ensure
      # Release the formula lock that `install` holds until `finish`.
      installer&.finish
    end

    it "refuses to build a bottle against a dependency without a bottle" do
      stub_formula_loader formula("homebrew-unbottled-dependency", url: "foo-1.0"), call_original: true
      f = formula("homebrew-bottle-build") do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        depends_on "homebrew-unbottled-dependency"
      end

      expect { described_class.new(f, build_bottle: true).install }
        .to raise_error(UnbottledError, /built from source\.\n  homebrew-unbottled-dependency\n/)
    end

    it "warns about deprecated options before building" do
      CoreTap.instance.new_formula_path("homebrew-deprecated-option").write <<~RUBY
        class HomebrewDeprecatedOption < Formula
          url "foo-1.0"
          option "with-new", "Build with the new thing"
          deprecated_option "with-old" => "with-new"
        end
      RUBY
      f = Formulary.factory("homebrew-deprecated-option", flags: ["--with-old"])
      allow(Sandbox).to receive(:run_or_fork).and_raise("build stopped")

      expect { described_class.new(f, ignore_deps: true).install }
        .to raise_error("build stopped")
        .and output(/^Warning: homebrew-deprecated-option: --with-old was deprecated; using --with-new instead\.$/)
        .to_stderr
    end

    context "with a local bottle" do
      let(:f) do
        f = TestballBottle.new
        f.local_bottle_path = TEST_FIXTURE_DIR/"bottles/testball_bottle-0.1.yosemite.bottle.tar.gz"
        f
      end

      it "removes the keg when the bottle cannot be poured", :aggregate_failures do
        allow(Utils::Bottles).to receive(:load_tab).and_raise("unreadable install receipt")

        expect { described_class.new(f, ignore_deps: true).install }.to raise_error("unreadable install receipt")
        expect(f.rack).not_to exist
      end

      it "keeps the bottle's formula in a keg built from source instead" do
        allow(Sandbox).to receive(:run_or_fork) do
          (f.prefix/"bin").mkpath
          FileUtils.touch f.prefix/"bin/helloworld"
        end
        # An installer whose parent already holds the formula locks does not take or release them.
        allow(described_class).to receive(:locked).and_return([f])

        described_class.new(f, ignore_deps: true, build_from_source_formulae: [f.full_name]).install

        expect((f.prefix/".brew/testball_bottle.rb").read).to include("class TestballBottle < Formula")
      end
    end
  end

  describe "#install_dependency with a linked dependency at its latest version" do
    let(:dependency_formula) { formula("homebrew-installed-dependency", url: "foo-1.0") }

    let(:dependency) do
      instance_double(Dependency, to_formula: dependency_formula, name: dependency_formula.name,
                                  options: Options.new)
    end

    let(:keg) { Keg.new(dependency_formula.prefix) }

    let(:tab) { Tab.empty }

    before do
      (dependency_formula.prefix/"bin").mkpath
      FileUtils.touch dependency_formula.prefix/"bin/homebrew-installed-dependency"
      tab.tabfile = dependency_formula.prefix/AbstractTab::FILENAME
      tab.write
      keg.link
    end

    it "restores it after refusing to replace an installation from another tap", :aggregate_failures do
      tab.source["tap"] = "homebrew-other/tap"
      tab.write

      expect { described_class.new(Testball.new).install_dependency(dependency) }
        .to raise_error(SystemExit)
        .and output(%r{homebrew-installed-dependency is already installed from homebrew-other/tap!}).to_stderr
      expect([keg.linked?, Pathname("#{keg}.tmp").exist?]).to eq([true, false])
    end

    it "restores it without an error when its installation was already attempted", :aggregate_failures do
      described_class.attempted << dependency_formula

      expect { described_class.new(Testball.new).install_dependency(dependency) }.not_to raise_error
      expect([keg.linked?, Pathname("#{keg}.tmp").exist?]).to eq([true, false])
    end
  end

  describe "#finish with a built keg", :no_api do
    before do
      allow(Homebrew::Install).to receive(:global_post_install)
      allow(Homebrew::EnvConfig).to receive(:sbom?).and_return(false)
    end

    def installer_for_built_keg(name, **options)
      f = formula(name, url: "foo-1.0")
      # Some of these share a name with a real formula, so never look up their siblings.
      allow(f).to receive(:link_overwrite_formulae).and_return([])
      (f.prefix/"bin").mkpath
      FileUtils.touch f.prefix/"bin/#{name}"
      described_class.new(f, **options)
    end

    it "explains how to run a skipped post-install step" do
      installer = installer_for_built_keg("homebrew-skipped-postinstall", skip_post_install: true)

      expect { installer.finish }.to output(a_string_including(<<~EOS)).to_stdout
        Skipping 'post_install' on request
        You can run it manually using:
          brew postinstall homebrew-skipped-postinstall
      EOS
    end

    it "explains how to run the post-install step left out of a bottle build" do
      installer = installer_for_built_keg("homebrew-bottle-postinstall", build_bottle: true)

      expect { installer.finish }.to output(a_string_including(<<~EOS)).to_stdout
        Skipping 'post_install' while building a bottle
        You can run it manually using:
          brew postinstall homebrew-bottle-postinstall
      EOS
    end

    it "uses the certificates from a newly installed ca-certificates when they are forced" do
      ENV["HOMEBREW_FORCE_BREWED_CA_CERTIFICATES"] = "1"
      installer = installer_for_built_keg("ca-certificates", skip_post_install: true)
      installer.finish
      pkgetc = installer.formula.pkgetc

      expect(ENV.to_h.slice("SSL_CERT_FILE", "GIT_SSL_CAINFO", "GIT_SSL_CAPATH")).to eq(
        "SSL_CERT_FILE" => "#{pkgetc}/cert.pem", "GIT_SSL_CAINFO" => "#{pkgetc}/cert.pem",
        "GIT_SSL_CAPATH" => pkgetc.to_s
      )
    end

    it "checks whether Git is available again after installing it" do
      expect(Utils::Git).to receive(:clear_available_cache)

      installer_for_built_keg("git", skip_post_install: true).finish
    end

    it "uses a newly installed curl when the system curl is too old" do
      allow(DevelopmentTools).to receive(:curl_handles_most_https_certificates?).and_return(false)
      installer = installer_for_built_keg("curl", skip_post_install: true)
      installer.finish

      expect(ENV.fetch("HOMEBREW_CURL")).to eq("#{installer.formula.opt_bin}/curl")
    end
  end

  describe "#link with a keg", :no_api do
    let(:f) { formula("homebrew-link-keg", url: "foo-1.0") }

    let(:keg) { Keg.new(f.prefix) }

    let(:linked_file) { HOMEBREW_PREFIX/"bin/homebrew-link-keg" }

    before do
      (f.prefix/"bin").mkpath
      (f.prefix/"bin/homebrew-link-keg").write("from the keg")
    end

    it "only links the opt prefix when linking is skipped", :aggregate_failures do
      expect { described_class.new(f, skip_link: true).link(keg) }.to output(a_string_including(<<~EOS)).to_stdout
        Skipping 'link' on request
        You can run it manually using:
          brew link homebrew-link-keg
      EOS
      expect([keg.optlinked?, keg.linked?]).to eq([true, false])
    end

    it "reports a failure to link the opt prefix" do
      error = Keg::LinkError.new(keg, f.prefix, f.opt_prefix, RuntimeError.new("opt is not writable"))
      allow(keg).to receive(:optlink).and_raise(error)

      expect { described_class.new(f, skip_link: true, quiet: true).link(keg) }
        .to output("Error: Failed to create #{f.opt_prefix}\n").to_stderr
        .and output("Builds that depend on homebrew-link-keg may fail.\nopt is not writable\n").to_stdout
    end

    it "relinks a keg that was already marked as linked", :aggregate_failures do
      keg.link

      expect { described_class.new(f).link(keg) }
        .to output("Warning: This keg was marked linked already, continuing anyway\n").to_stderr
      expect(keg).to be_linked
    end

    it "explains how to retry when the keg cannot be linked", :aggregate_failures do
      error = Keg::LinkError.new(keg, f.bin, HOMEBREW_PREFIX/"bin", RuntimeError.new("bin is not writable"))
      allow(keg).to receive(:link).and_raise(error)
      installer = described_class.new(f)

      expect { installer.link(keg) }
        .to output("Error: Could not link homebrew-link-keg into #{HOMEBREW_PREFIX}.\n").to_stderr
        .and output("bin is not writable\n\nYou can try again using:\n  brew link homebrew-link-keg\n").to_stdout
      expect(installer.show_summary_heading?).to be(true)
    end

    context "with a file in the way" do
      before do
        linked_file.dirname.mkpath
        linked_file.write("in the way")
      end

      it "lists the conflicting files when the formula may not overwrite them", :aggregate_failures do
        expect { described_class.new(f).link(keg) }
          .to output("Error: Could not link homebrew-link-keg into #{HOMEBREW_PREFIX}.\n").to_stderr
          .and output(/\nPossible conflicting files are:\n#{Regexp.escape(linked_file.to_s)}\n/).to_stdout
        expect(linked_file.read).to eq("in the way")
      end

      it "backs up the files that the formula may overwrite", :aggregate_failures do
        allow(f).to receive(:link_overwrite?).with(linked_file).and_return(true)
        backup_dir = HOMEBREW_CACHE/"Backup"

        expect { described_class.new(f).link(keg) }
          .to output("Warning: These files were overwritten during the `brew link` step:\n").to_stderr
          .and output("#{linked_file}\n\nThey have been backed up to: #{backup_dir}\n").to_stdout
        expect([(backup_dir/"bin/homebrew-link-keg").read, linked_file.read]).to eq(["in the way", "from the keg"])
      end

      it "restores the backed up files when linking fails unexpectedly", :aggregate_failures do
        allow(f).to receive(:link_overwrite?).with(linked_file).and_return(true)
        attempts = 0
        allow(keg).to receive(:link).and_wrap_original do |original, **options|
          raise "disk failure" if (attempts += 1) > 1

          original.call(**options)
        end

        expect { described_class.new(f, debug: true).link(keg) }.to raise_error("disk failure")
          .and output(/^Error: An unexpected error prevented linking homebrew-link-keg into/).to_stderr
        expect(linked_file.read).to eq("in the way")
      end
    end
  end

  describe "#problem_if_output" do
    it "warns about an audit problem and asks for a summary heading", :aggregate_failures do
      installer = described_class.new(Testball.new)

      expect { installer.problem_if_output("Unexpected files in bin") }
        .to output("Warning: Unexpected files in bin\n").to_stderr
      expect(installer.show_summary_heading?).to be(true)
    end
  end

  describe "#clean" do
    it "carries on with the installation when cleaning fails", :aggregate_failures do
      installer = described_class.new(Testball.new)
      allow(Cleaner).to receive(:new).and_raise("unreadable keg")

      expect { installer.clean }
        .to output(a_string_starting_with("Warning: The cleaning step did not complete successfully\n")).to_stderr
      expect([Homebrew.failed?, installer.show_summary_heading?]).to eq([true, true])
    end
  end
end
