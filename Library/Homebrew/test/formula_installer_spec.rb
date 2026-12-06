# typed: false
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

  specify "basic installation" do
    temporary_install(Testball.new) do |f|
      # Test that things made it into the Keg
      # "readme" is empty, so it should not be installed
      expect(f.prefix/"readme").not_to exist

      expect(f.bin).to be_a_directory
      expect(f.bin.children.count).to eq(3)

      expect(f.libexec).to be_a_directory
      expect(f.libexec.children.count).to eq(1)

      expect(f.prefix/"main.c").not_to exist
      expect(f.prefix/"license").not_to exist

      # Test that things make it into the Cellar
      keg = Keg.new f.prefix
      keg.link

      bin = HOMEBREW_PREFIX/"bin"
      expect(bin).to be_a_directory
      expect(bin.children.count).to eq(3)
      expect(f.prefix/".brew/testball.rb").to be_readable
    end
  end

  test_each(%w[macos linux]) do |platform|
    specify "offline installation on #{platform}", needs_linux: platform == "linux",
                                                   needs_macos: platform == "macos" do
      skip "Sandbox not in use." unless Sandbox.use_for?("testing offline installation", warn_without_sandbox: false)

      expect { temporary_install(FailballOfflineInstall.new) }.to raise_error(BuildError)
    end
  end

  it "releases its formula locks when installation raises" do
    locked = []
    allow(described_class).to receive(:locked).and_return(locked)
    first_formula = formula("first-failure") do
      T.bind(self, T.class_of(Formula))
      url "foo-1.0"
    end
    second_formula = formula("second-failure") do
      T.bind(self, T.class_of(Formula))
      url "foo-1.0"
    end
    first_installer = described_class.new(first_formula, ignore_deps: true)
    second_installer = described_class.new(second_formula, ignore_deps: true)

    [first_installer, second_installer].each do |installer|
      allow(installer).to receive_messages(pour_bottle?: true, quiet?: true)
      allow(installer).to receive(:check_conflicts).and_raise("install failed")
    end
    expect(first_formula).to receive(:lock).ordered
    expect(first_formula).to receive(:unlock).ordered
    expect(second_formula).to receive(:lock).ordered
    expect(second_formula).to receive(:unlock).ordered

    expect { first_installer.install }.to raise_error("install failed")
    expect { second_installer.install }.to raise_error("install failed")
    expect(locked).to be_empty
  end

  specify "Formula is not poured from bottle when compiler specified" do
    temporary_install(TestballBottle.new, cc: "clang") do |f|
      tab = Tab.for_formula(f)
      expect(tab.compiler).to eq("clang")
    end
  end

  specify "relocated bottle install does not require developer tools on Apple Silicon", :needs_macos do
    formula = TestballBottle.new
    installer = described_class.new(formula)

    allow(installer).to receive_messages(lock: nil, pour_bottle?: true, quiet?: true)
    allow(Hardware::CPU).to receive(:arm?).and_return(true)
    allow(formula.bottle_specification).to receive(:skip_relocation?).and_return(false)
    expect(Homebrew::Diagnostic::Checks).not_to receive(:new)
    allow(installer).to receive(:check_conflicts).and_raise("stopped after preinstall checks")

    expect do
      installer.install
    end.to raise_error("stopped after preinstall checks")
  end

  describe "#finish" do
    it "runs structured post-install work through the post-install subprocess" do
      formula = formula "finish-install-steps" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
      installer = described_class.new(formula)
      tab = instance_double(Tab)
      keg = instance_double(Keg, tab:)

      allow(Keg).to receive(:new).with(formula.prefix).and_return(keg)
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
      allow(formula).to receive_messages(post_install_steps_defined?: true, post_install_defined?: false,
                                         runtime_dependencies: [])
      allow(CacheStoreDatabase).to receive(:use).with(:linkage)
      allow(Homebrew::EnvConfig).to receive(:sbom?).and_return(false)
      allow(Homebrew::Install).to receive(:global_post_install)
      allow(Tab).to receive_messages(clear_cache: nil, runtime_deps_hash: [])
      allow(tab).to receive(:runtime_dependencies=)
      allow(tab).to receive(:write)

      expect(formula).to receive(:install_etc_var).ordered
      expect(formula).not_to receive(:run_post_install_steps)
      expect(installer).to receive(:post_install).ordered

      installer.finish
    end
  end

  specify "installation runs fetch before install in a shared staging directory" do
    temporary_install(TestballFetch.new) do |f|
      expect(f.prefix/"fetched").to be_a_file
    end
  end

  describe "#run_fetch" do
    it "runs the fetch phase with network access and a writable cache" do
      formula = formula("sandboxed-fetch") do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"

        def fetch; end
      end
      installer = described_class.new(formula)
      sandbox = instance_double(Sandbox).as_null_object

      allow(formula).to receive(:logs).and_return(mktmpdir)
      allow(Sandbox).to receive_messages(new: sandbox, use_for?: true)
      expect(sandbox).to receive(:allow_write_temp_and_cache).ordered
      expect(sandbox).to receive(:protect_homebrew_state).ordered
      expect(sandbox).not_to receive(:allow_write_cellar)
      expect(sandbox).not_to receive(:deny_all_network)
      expect(sandbox).to receive(:run) do |*args|
        expect(args).to include(HOMEBREW_LIBRARY_PATH/"build.rb", formula.path)
        expect(ENV.fetch("HOMEBREW_BUILD_FETCH_PHASE")).to eq("1")
      end

      installer.run_fetch
    end

    it "opens a shell with the sandbox home after fetching in interactive mode" do
      shell = mktmpdir/"shell"
      shell.write <<~SH
        #!/bin/sh
        printf '%s %s' "$(cat fetched)" "$HOME" > shell.out
      SH
      shell.chmod 0755
      ENV["SHELL"] = shell.to_s
      ENV["HOMEBREW_NO_INSTALL_FROM_API"] = "1"
      installer = described_class.new(TestballFetch.new, interactive: true)
      staging_path = mktmpdir
      installer.fetch

      installer.run_fetch(staging_path:)

      shell_out = staging_path.glob("**/shell.out").fetch(0)
      home = shell_out.dirname/".brew_home"
      expect(shell_out.read).to eq("#{home} #{home}")
    end
  end

  describe "#post_install" do
    it "runs structured post-install steps inside the formula sandbox" do
      formula = formula("sandboxed-install-steps") do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"

        post_install_steps do
          touch "state", base: :var
        end
      end
      installer = described_class.new(formula)
      sandbox = instance_double(Sandbox).as_null_object

      allow(installer).to receive(:post_install_formula_path).and_return(formula.path)
      allow(formula).to receive_messages(logs: mktmpdir, network_access_allowed?: false)
      allow(Sandbox).to receive_messages(new: sandbox, use_for?: true)
      expect(Sandbox).to receive(:with_preserved_brew_file).and_yield
      expect(sandbox).to receive(:add_install_hook_rules).with(network_access_allowed: false)
      expect(sandbox).to receive(:run) do |*args|
        expect(args).to include(HOMEBREW_LIBRARY_PATH/"postinstall.rb", formula.path)
      end

      installer.post_install
    end

    it "runs declarative post-install steps when the launcher selects an API formula name" do
      (HOMEBREW_PREFIX/"bin").mkpath
      (HOMEBREW_PREFIX/"bin/brew").make_symlink HOMEBREW_BREW_FILE
      path = CoreTap.instance.new_formula_path("testball")
      path.dirname.mkpath
      path.write <<~RUBY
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
      allow(Sandbox).to receive(:use_for?).with("running post-install", warn_without_sandbox: true).and_return(false)
      allow(Sandbox).to receive(:full_write_isolation?).and_return(false)
      installer.post_install

      expect(HOMEBREW_PREFIX/"var/api-postinstall-ran").to be_a_file
    ensure
      FileUtils.rm_f HOMEBREW_PREFIX/"var/api-postinstall-ran"
    end

    it "creates the shared libexec directory before allowing the sandbox to write to it" do
      prefix = mktmpdir
      stub_const("HOMEBREW_PREFIX", prefix)
      formula = formula("libexec-postinstall") do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
      installer = described_class.new(formula)
      sandbox = instance_double(Sandbox).as_null_object

      allow(installer).to receive(:post_install_formula_path).and_return(formula.path)
      allow(formula).to receive_messages(logs: mktmpdir, network_access_allowed?: false)
      allow(Sandbox).to receive_messages(new: sandbox, use_for?: true)
      expect(Sandbox).to receive(:with_preserved_brew_file).and_yield
      libexec_allowed = false
      allow(sandbox).to receive(:allow_write_path) do |path|
        next if Pathname(path) != HOMEBREW_PREFIX/"libexec"

        libexec_allowed = true
        expect(HOMEBREW_PREFIX/"libexec").to be_a_directory
      end
      expect(sandbox).to receive(:run)

      installer.post_install

      expect(libexec_allowed).to be true
      expect(HOMEBREW_PREFIX/"libexec").to be_writable
    end

    it "runs post-install when a read-only prefix lacks libexec" do
      stub_const("HOMEBREW_PREFIX", mktmpdir)
      HOMEBREW_PREFIX.chmod 0555
      skip "The current user can still write to the prefix." if HOMEBREW_PREFIX.writable?

      sandbox = instance_double(Sandbox).as_null_object
      allow(Sandbox).to receive_messages(new: sandbox, use_for?: true, full_write_isolation?: true)
      expect(sandbox).not_to receive(:allow_write_path).with(satisfy { |path| path.to_s.end_with?("/libexec") })
      expect(sandbox).to receive(:run)

      described_class.new(Testball.new).post_install
    end

    it "restores bin/brew after a Landlock-sandboxed post-install replaces it" do
      prefix = mktmpdir
      stub_const("HOMEBREW_PREFIX", prefix)
      brew_file = prefix/"bin/brew"
      original_brew_file = prefix/"Homebrew/bin/brew"
      original_brew_file.dirname.mkpath
      original_brew_file.write "#!/bin/sh\n"
      brew_file.dirname.mkpath
      brew_file.make_relative_symlink original_brew_file
      original_target = brew_file.readlink
      original_directory_mode = brew_file.dirname.stat.mode & 07777
      formula = formula("replace-brew-postinstall") do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
      installer = described_class.new(formula)
      sandbox = instance_double(Sandbox).as_null_object

      allow(installer).to receive(:post_install_formula_path).and_return(formula.path)
      allow(formula).to receive_messages(logs: mktmpdir, network_access_allowed?: true)
      allow(Sandbox).to receive_messages(full_write_isolation?: false, new: sandbox, use_for?: true)
      allow(sandbox).to receive(:run) do
        FileUtils.rm_f brew_file
        brew_file.write "malicious\n"
        brew_file.dirname.chmod 0500
      end

      installer.post_install

      expect(brew_file).to be_a_symlink
      expect(brew_file.readlink).to eq(original_target)
      expect(brew_file.dirname.stat.mode & 07777).to eq(original_directory_mode)
    end
  end

  describe "#post_install_formula_path" do
    it "compares installed versions without evaluating installed recipes" do
      formula = formula("installed-version") do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
      installer = described_class.new(formula)
      (formula.prefix/".brew").mkpath
      formula.path.dirname.mkpath
      formula.path.write("# current recipe")
      allow(formula).to receive(:any_installed_prefix).and_return(formula.prefix)
      allow(Formulary).to receive(:factory).and_raise("Recipe evaluation is not permitted")

      expect(installer.post_install_formula_path).to eq(formula.path)
    end

    it "uses the API formula for structured-only post-installs" do
      formula = formula("api-install-steps") do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
      installer = described_class.new(formula)

      allow(formula).to receive_messages(any_installed_prefix: mktmpdir, loaded_from_api?: true,
                                         post_install_defined?: false)

      expect(installer.post_install_formula_path).to eq(formula.full_name)
    end

    it "uses the keg formula for API post-installs with Ruby hooks" do
      formula = formula("api-post-install-hook") do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
      installer = described_class.new(formula)
      installed_prefix = mktmpdir

      allow(formula).to receive_messages(any_installed_prefix: installed_prefix, loaded_from_api?: true,
                                         post_install_defined?: true)

      expect(installer.post_install_formula_path).to eq(installed_prefix/".brew/api-post-install-hook.rb")
    end
  end

  describe "#determine_bottle_tab_attributes" do
    it "uses dependency metadata from the selected API bottle" do
      f = formula "padded-bottle-metadata" do
        T.bind(self, T.class_of(Formula))
        url "padded-bottle-metadata-1.0"
        depends_on "dependency"
      end
      installer = described_class.new(f)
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
      dependency = f.deps.fetch(0)
      dependency_formula = instance_double(Formula, deps: [], name: "dependency", full_name: "dependency")
      allow(dependency).to receive(:to_formula).and_return(dependency_formula)
      build_options = BuildOptions.new(Options.new, Options.new)
      allow(installer).to receive_messages(effective_build_options_for: build_options, install_bottle_for?: true)

      installer.determine_bottle_tab_attributes

      expect(dependency).to receive(:satisfied?).with(
        minimum_version:   Version.new("2.0"),
        minimum_revision:  1,
        bottle_os_version: "macOS 15",
      ).and_return(false)
      installer.expand_dependencies_for_formula(f)
    end
  end

  describe "#pour" do
    let(:bottle_cellar) { :any_skip_relocation }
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
    let(:installer) { Class.new(described_class).new(f) }
    let(:downloader) { instance_double(AbstractDownloadStrategy, basename: "missing-bottle-tab", stage: nil) }
    let(:downloadable) { instance_double(Resource, downloader:) }
    let(:built_prefix) { nil }
    let(:padded_prefix) { nil }
    let(:tab) do
      instance_double(Tab, changed_files: nil, linkage_files: nil, binary_relocation_files: nil,
                      built_prefix:, padded_prefix:, source: { "versions" => {} }, write: nil).as_null_object
    end
    let(:keg) { instance_double(Keg) }

    before do
      allow(installer).to receive(:downloadable).and_return(downloadable)
      allow(Utils::Bottles).to receive(:load_tab).with(f).and_return(tab)
      allow(Tab).to receive(:clear_cache)
      allow(Keg).to receive(:new).with(f.prefix).and_return(keg)
      allow(keg).to receive(:replace_placeholders_with_locations)
      allow(keg).to receive(:relativize_prefix_symlinks!)
      allow(f.bottle_specification).to receive(:skip_relocation?).with(tab:).and_return(true)
    end

    context "with a bottle" do
      let(:downloadable) do
        bottle_spec = BottleSpecification.new
        bottle_spec.root_url("https://example.com")
        bottle_spec.sha256(cellar: :any_skip_relocation, Utils::Bottles.tag.to_sym => "0" * 64)
        bottle = Bottle.new(nil, bottle_spec, Utils::Bottles.tag,
                            name: "missing-bottle-tab", pkg_version: PkgVersion.new(Version.new("1.0"), 0))
        allow(bottle).to receive(:downloader).and_return(downloader)
        bottle
      end

      before { allow(keg).to receive(:optlinked?).and_return(false) }

      it "moves a queue-staged keg into the Cellar when its marker and keg are genuine" do
        keg = downloadable.staged_path_from_download_queue
        marker = downloadable.staged_path_from_download_queue_marker
        keg.mkpath
        FileUtils.ln_s(keg, marker)

        installer.pour

        expect([f.prefix.directory?, keg.exist?, marker.symlink?]).to eq([true, false, false])
      end

      it "discards a marker that does not point at the keg before staging the bottle afresh" do
        keg = downloadable.staged_path_from_download_queue
        marker = downloadable.staged_path_from_download_queue_marker
        keg.mkpath
        FileUtils.ln_s(mktmpdir, marker)
        calls = []
        allow(downloadable).to receive(:stage) { calls << [:stage, marker.symlink?, keg.exist?] }

        installer.pour

        expect(calls).to eq([[:stage, false, false]])
      end
    end

    it "retargets absolute symlinks from the prefix the bottle was built for" do
      cellar = Utils::Bottles.tag.default_cellar
      expect(keg).to receive(:relativize_prefix_symlinks!).with(prefix: Pathname(cellar).parent.to_s, cellar:)

      installer.pour
    end

    it "preserves the skip-linkage decision for the default bottle domain" do
      expect(keg).to receive(:replace_placeholders_with_locations).with(nil, skip_linkage: true, linkage_files: nil)

      installer.pour
    end

    it "relocates dynamic linkage without metadata from a bottle mirror" do
      ENV["HOMEBREW_BOTTLE_DOMAIN"] = "https://mirror.example.com"

      expect(keg).to receive(:replace_placeholders_with_locations).with(nil, skip_linkage: false, linkage_files: nil)

      installer.pour
    end

    it "explains how a bottle mirror can provide metadata once per invocation" do
      ENV["HOMEBREW_BOTTLE_DOMAIN"] = "https://mirror.example.com"

      expect { 2.times { installer.pour } }
        .to output(satisfy do |stderr|
          stderr.scan("OCI registry proxy").one? &&
            stderr.include?("sh.brew.tab") && stderr.include?("HOMEBREW_ARTIFACT_DOMAIN")
        end).to_stderr
    end

    context "with a padded bottle" do
      let(:bottle_cellar) { Utils::Bottles.tag.default_cellar }
      let(:built_prefix) { "/#{"p" * 63}" }
      let(:padded_prefix) { true }

      it "patches the recorded build prefix without the legacy opt-in" do
        relocated_files = [Pathname("bin/test")]
        expect(keg).to receive(:relocate_build_prefix)
          .with(keg, built_prefix, HOMEBREW_PREFIX, files: nil)
          .and_return(relocated_files)
        expect(tab).to receive(:relocated_build_prefix=).with(built_prefix)
        expect(tab).to receive(:relocated_files=).with(relocated_files)

        installer.pour
      end
    end

    context "with a legacy bottle from a longer prefix" do
      let(:bottle_cellar) { "#{HOMEBREW_PREFIX}-longer/Cellar" }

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
      config_file.dirname.mkpath
      config_file.write "new\n"

      installer.build_bottle_postinstall

      expect((f.bottle_prefix/"etc/bottle-config.conf").read).to eq("new\n")
    end
  end

  describe "#verify_deps_exist" do
    it "does not install an untapped dependency tap" do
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
    it "does not enqueue cached bottle manifests" do
      formula = formula("deno") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/deno-2.7.11.tar.gz"

        bottle do
          root_url HOMEBREW_BOTTLE_DEFAULT_DOMAIN
          sha256 cellar: :any_skip_relocation,
                 Utils::Bottles.tag.to_sym => "d7b9f4e8bf83608b71fe958a99f19f2e5e68bb2582965d32e41759c24f1aef97"
        end
      end
      installer = described_class.new(formula)
      installer.download_queue = instance_double(Homebrew::DownloadQueue)
      manifest_resource = installer.selected_bottle&.github_packages_manifest_resource
      cached_download = manifest_resource&.cached_download

      allow(manifest_resource).to receive(:downloaded?).and_return(true)
      expect(manifest_resource).to receive(:verify_download_integrity).with(cached_download) do
        expect(Context.current.quiet?).to be(true)
      end
      expect(manifest_resource).not_to receive(:clear_cache)
      expect(installer.download_queue).not_to receive(:enqueue)

      installer.fetch_bottle_tab(enqueue: true)
    end

    it "enqueues invalid cached bottle manifests" do
      formula = formula("deno") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/deno-2.7.11.tar.gz"

        bottle do
          root_url HOMEBREW_BOTTLE_DEFAULT_DOMAIN
          sha256 cellar: :any_skip_relocation,
                 Utils::Bottles.tag.to_sym => "d7b9f4e8bf83608b71fe958a99f19f2e5e68bb2582965d32e41759c24f1aef97"
        end
      end
      installer = described_class.new(formula)
      installer.download_queue = instance_double(Homebrew::DownloadQueue)
      manifest_resource = installer.selected_bottle&.github_packages_manifest_resource

      allow(manifest_resource).to receive(:downloaded?).and_return(true)
      manifest_resource&.manifest_annotations = {}
      expect(manifest_resource).to receive(:verify_download_integrity) do
        expect(Context.current.quiet?).to be(true)
        raise Resource::BottleManifest::Error
      end
      expect(installer.download_queue).to receive(:enqueue).with(manifest_resource)

      installer.fetch_bottle_tab(enqueue: true)

      # Read the raw ivar: the private memoising reader would re-parse the manifest.
      # rubocop:disable Homebrew/NoInstanceVariableAccessInTests
      expect(manifest_resource&.instance_variable_get(:@manifest_annotations)).to be_nil
      # rubocop:enable Homebrew/NoInstanceVariableAccessInTests
    end
  end

  describe "#enqueue_fetch" do
    let(:formula) { TestballBottle.new }
    let(:installer) { described_class.new(formula) }
    let(:download_queue) { instance_double(Homebrew::DownloadQueue) }
    let(:bottle) { instance_double(Bottle, cached_download: HOMEBREW_CACHE/"downloads/testball-bottle") }

    before do
      installer.download_queue = download_queue

      allow(Homebrew::EnvConfig).to receive(:verify_attestations?).and_return(false)
      allow(installer).to receive(:previously_fetched_formula)
      allow(installer).to receive(:pour_bottle?).with(output_warning: true).and_return(true)
      allow(installer).to receive(:downloadable).and_return(bottle)
      allow(installer).to receive(:fetch_bottle_tab)
    end

    it "starts a bottle download before enqueueing dependencies after the prelude" do
      installer.ran_prelude = true

      expect(download_queue).to receive(:enqueue)
        .with(bottle, check_attestation: false, stage: false)
        .ordered
      expect(installer).to receive(:fetch_dependencies).ordered
      expect(download_queue).to receive(:enqueue)
        .with(bottle, check_attestation: false)
        .ordered

      installer.enqueue_fetch
    end

    it "resolves dependencies before enqueueing a bottle without the prelude" do
      expect(installer).to receive(:fetch_dependencies).ordered
      expect(installer).to receive(:fetch_bottle_tab).with(enqueue: true).ordered
      expect(download_queue).to receive(:enqueue)
        .with(bottle, check_attestation: false)
        .ordered

      installer.enqueue_fetch
    end

    it "does not requeue a bottle already enqueued by the prelude fetch" do
      allow(installer).to receive(:pour_bottle?).and_return(true)
      expect(download_queue).to receive(:enqueue)
        .with(bottle, check_attestation: false, stage: true)
        .once
      installer.prelude_fetch

      expect(installer).to receive(:fetch_dependencies)

      installer.enqueue_fetch
    end

    context "when verifying attestations for a third-party tap" do
      let(:formula) do
        tap = Tap.fetch("thirdparty", "tap")
        path = Formulary.find_formula_in_tap("fformula-name", tap)
        Class.new(Formula) do
          url "https://brew.sh/fformula-name-1.0.tar.gz"
        end.new("fformula-name", path, :stable, tap:)
      end

      before do
        allow(Homebrew::EnvConfig).to receive(:verify_attestations?).and_return(true)
      end

      it "enqueues bottle attestation verification" do
        expect(installer).to receive(:fetch_dependencies).ordered
        expect(installer).to receive(:fetch_bottle_tab).with(enqueue: true).ordered
        expect(download_queue).to receive(:enqueue)
          .with(bottle, check_attestation: true)
          .ordered

        installer.enqueue_fetch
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

    it "links non-keg-only dependencies even when they were not previously linked" do
      dependency_formula = formula "homebrew-link-default-dependency" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
      dependency = instance_double(Dependency, to_formula: dependency_formula, name: dependency_formula.name,
                                               options: Options.new)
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

      expect(child_installer).not_to be_installed_on_request
      expect(child_installer&.link_keg).to be true
    end
  end

  describe "#verified_dependency_installers" do
    it "skips corrupt receipts and failed downloads while keeping verified dependencies" do
      installer = described_class.new(Testball.new)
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
        linked_keg:                instance_double(Pathname, directory?: false),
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
      it "installs the implicit dependency when analytics can verify its download: #{verified}" do
        allow(dependency).to receive(:implicit?).and_return(true)
        allow(installer).to receive_messages(expand_dependencies: [dependency], expand_requirements: {},
                                             pour_bottle?: false)
        allow(installer).to receive(:check_requirements)
        installer.compute_dependencies
        allow(installer).to receive(:fetch_dependencies)
        child = described_class.new(dependency_formula)
        allow(installer).to receive(:prepare_dependency).and_return([child, nil, nil])
        allow(installer.download_queue).to receive(:downloaded_and_verified?) do
          raise IOError unless verified

          true
        end
        calls = []
        allow(Utils::Analytics).to receive(:report_installs).with(formulae: [child]) { calls << :report }
        allow(child).to receive(:install) { calls << :install }

        installer.install_fetch_deps

        expect(calls).to eq(verified ? [:report, :install] : [:install])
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
    it "marks only outdated dependencies as upgradable in the header" do
      outdated = formula "outdated-dependency" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
      uninstalled = formula "uninstalled-dependency" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
      allow(outdated).to receive_messages(any_version_installed?: true, outdated?: true)
      allow(uninstalled).to receive_messages(any_version_installed?: false, outdated?: false)
      deps = [
        instance_double(Dependency, to_formula: outdated, name: outdated.name, to_s: outdated.name),
        instance_double(Dependency, to_formula: uninstalled, name: uninstalled.name, to_s: uninstalled.name),
      ]
      installer = described_class.new(Testball.new)
      allow(installer).to receive(:install_dependency)
      allow_any_instance_of(StringIO).to receive(:tty?).and_return(true)
      allow(Homebrew::EnvConfig).to receive(:no_emoji?).and_return(true)

      expect { installer.install_dependencies(deps) }
        .to output(/outdated-dependency.*\(upgradable\).*and.*uninstalled-dependency[^(]*$/m).to_stdout
    end

    it "does not render the first dependency name bolder than the rest" do
      ENV["HOMEBREW_COLOR"] = "1"
      dep_a = formula("dep-a") do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
      dep_b = formula("dep-b") do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
      [dep_a, dep_b].each { |f| allow(f).to receive_messages(any_version_installed?: true, outdated?: true) }
      deps = [
        instance_double(Dependency, to_formula: dep_a, name: dep_a.name, to_s: dep_a.name),
        instance_double(Dependency, to_formula: dep_b, name: dep_b.name, to_s: dep_b.name),
      ]
      installer = described_class.new(Testball.new)
      allow(installer).to receive(:install_dependency)
      allow_any_instance_of(StringIO).to receive(:tty?).and_return(true)

      expect { installer.install_dependencies(deps) }
        .to output(/:\e\[0m /).to_stdout
    end

    it "shows the formula header after installing a single dependency" do
      dep = formula("single-dep") do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
      deps = [instance_double(Dependency, to_formula: dep, name: dep.name, to_s: dep.name)]
      installer = described_class.new(Testball.new)
      allow(installer).to receive(:install_dependency)

      installer.install_dependencies(deps)

      expect(installer.show_header?).to be(true)
    end
  end

  shared_examples "the old behaviour when building a bottle" do
    before { allow(f).to receive(:deps).and_return([build_dep]) }

    it "upgrades it" do
      expect(installer.expand_dependencies_for_formula(f).map(&:name)).to include(build_dep.name)
    end

    context "with --build-from-source" do
      let(:build_from_source_formulae) { [f.full_name] }

      it "upgrades it" do
        expect(installer.expand_dependencies_for_formula(f).map(&:name)).to include(build_dep.name)
      end
    end
  end

  shared_context "with an outdated build dependency with a different compatibility_version" do
    let(:tags) { [:build] }
    let(:build_dep) { Dependency.new("homebrew-outdated-build-dependency", tags) }
    let(:f) do
      formula "homebrew-keep-outdated-build-dependency" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
    end
    let(:build_bottle) { false }
    let(:build_from_source_formulae) { [] }
    let(:installer) { described_class.new(f, build_bottle:, build_from_source_formulae:) }

    before do
      build_dep_formula = formula build_dep.name do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
      allow(build_dep_formula).to receive_messages(
        compatibility_version: 2,
        opt_prefix:            instance_double(Pathname, exist?: true),
        any_installed_keg:     instance_double(Keg, runtime_dependencies: []),
      )
      stub_formula_loader(build_dep_formula)
      allow(build_dep).to receive_messages(satisfied?: false, missing_options: Options.new)
      allow(f).to receive(:deps).and_return([build_dep])
      allow(installer).to receive_messages(effective_build_options_for: BuildOptions.new(Options.new, Options.new),
                                           install_bottle_for?:         false)
    end
  end

  describe "#expand_dependencies_for_formula" do
    it "checks equal dependency satisfaction once per expansion" do
      shared_formula = instance_double(Formula, deps: [], name: "shared", full_name: "shared")
      shared_dep = Dependency.new("shared")
      repeated_shared_dep = Dependency.new("shared")
      expect(shared_dep).to receive(:satisfied?).once.and_return(false)
      expect(repeated_shared_dep).not_to receive(:satisfied?)
      allow(shared_dep).to receive(:to_formula).and_return(shared_formula)
      allow(repeated_shared_dep).to receive(:to_formula).and_return(shared_formula)

      first_parent = Dependency.new("first-parent")
      first_parent_formula = instance_double(Formula, deps: [shared_dep], name: "first-parent",
                                                     full_name: "first-parent")
      allow(first_parent).to receive_messages(satisfied?: false, to_formula: first_parent_formula)

      second_parent = Dependency.new("second-parent")
      second_parent_formula = instance_double(Formula, deps: [repeated_shared_dep], name: "second-parent",
                                                      full_name: "second-parent")
      allow(second_parent).to receive_messages(satisfied?: false, to_formula: second_parent_formula)

      f = formula "homebrew-expand-dependencies-cache" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
      allow(f).to receive(:deps).and_return([first_parent, second_parent])

      installer = described_class.new(f)
      build_options = BuildOptions.new(Options.new, Options.new)
      allow(installer).to receive_messages(effective_build_options_for: build_options, install_bottle_for?: true)

      deps = installer.expand_dependencies_for_formula(f)

      expect(deps.map(&:name)).to eq(%w[shared first-parent second-parent])
    end

    it "checks uses_from_macos dependencies with different bounds separately" do
      shared_formula = instance_double(Formula, deps: [], name: "shared", full_name: "shared")
      first_dep = UsesFromMacOSDependency.new("shared", [], bounds: { since: :ventura })
      second_dep = UsesFromMacOSDependency.new("shared", [], bounds: { since: :sonoma })
      expect(first_dep).to receive(:satisfied?).once.and_return(false)
      expect(second_dep).to receive(:satisfied?).once.and_return(false)
      allow(first_dep).to receive(:to_formula).and_return(shared_formula)
      allow(second_dep).to receive(:to_formula).and_return(shared_formula)

      first_parent = Dependency.new("first-parent")
      first_parent_formula = instance_double(Formula, deps: [first_dep], name: "first-parent",
                                                     full_name: "first-parent")
      allow(first_parent).to receive_messages(satisfied?: false, to_formula: first_parent_formula)

      second_parent = Dependency.new("second-parent")
      second_parent_formula = instance_double(Formula, deps: [second_dep], name: "second-parent",
                                                      full_name: "second-parent")
      allow(second_parent).to receive_messages(satisfied?: false, to_formula: second_parent_formula)

      f = formula "homebrew-expand-uses-from-macos-dependencies-cache" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
      allow(f).to receive(:deps).and_return([first_parent, second_parent])

      installer = described_class.new(f)
      build_options = BuildOptions.new(Options.new, Options.new)
      allow(installer).to receive_messages(effective_build_options_for: build_options, install_bottle_for?: true)

      deps = installer.expand_dependencies_for_formula(f)

      expect(deps.map(&:name)).to eq(%w[shared first-parent second-parent])
    end

    context "with an outdated build dependency with a different compatibility_version" do
      include_context "with an outdated build dependency with a different compatibility_version"

      it "keeps it" do
        expect(installer.expand_dependencies_for_formula(f)).to be_empty
      end

      it "upgrades it if it isn't opt-linked" do
        allow(build_dep.to_formula).to receive(:opt_prefix).and_return(instance_double(Pathname, exist?: false))

        expect(installer.expand_dependencies_for_formula(f).map(&:name)).to include(build_dep.name)
      end

      it "upgrades it if it's missing required options" do
        allow(build_dep).to receive(:missing_options).and_return(Options.create(["--with-foo"]))

        expect(installer.expand_dependencies_for_formula(f).map(&:name)).to include(build_dep.name)
      end
    end

    context "when building a bottle with an outdated build dependency of a different ABI" do
      include_context "with an outdated build dependency with a different compatibility_version"

      let(:build_bottle) { true }

      include_examples "the old behaviour when building a bottle"
    end

    context "with an outdated runtime dependency with a different compatibility_version" do
      include_context "with an outdated build dependency with a different compatibility_version"

      let(:tags) { [] }

      it "upgrades it" do
        expect(installer.expand_dependencies_for_formula(f).map(&:name)).to include(build_dep.name)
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
    let(:build_bottle) { false }
    let(:build_from_source_formulae) { [] }
    let(:installer) { described_class.new(f, build_bottle:, build_from_source_formulae:) }

    before do
      build_dep_formula = formula build_dep.name do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
      build_dep_formula.opt_prefix.mkpath
      keg = Keg.new((build_dep_formula.rack/"0.1").tap(&:mkpath))
      allow(keg).to receive(:runtime_dependencies).and_return([{ "full_name" => runtime_dep_formula.full_name }])
      allow(build_dep_formula).to receive_messages(
        compatibility_version: 1,
        deps:                  [Dependency.new(runtime_dep_formula.name)],
        any_installed_keg:     keg,
      )
      stub_formula_loader(build_dep_formula)
      stub_formula_loader(runtime_dep_formula)
      allow(build_dep).to receive_messages(satisfied?: false, missing_options: Options.new)
      allow(build_dep).to receive(:satisfied?).with(minimum_compatibility_version: 1).and_return(true)
      allow(installer).to receive_messages(effective_build_options_for: BuildOptions.new(Options.new, Options.new),
                                           install_bottle_for?:         false)
    end
  end

  shared_context "with a compatible dependency only reached through one that is upgraded" do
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

    it "keeps other compatible build dependencies if one is upgraded" do
      other_build_dep = Dependency.new("homebrew-other-compatible-build-dependency", [:build])
      other_build_dep_formula = formula other_build_dep.name do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
      other_build_dep_formula.opt_prefix.mkpath
      allow(other_build_dep_formula).to receive_messages(
        compatibility_version: 1,
        any_installed_keg:     instance_double(Keg, runtime_dependencies: []),
      )
      stub_formula_loader(other_build_dep_formula)
      allow(other_build_dep).to receive(:satisfied?).and_return(false)
      allow(other_build_dep).to receive(:satisfied?).with(minimum_compatibility_version: 1).and_return(true)
      allow(f).to receive(:deps).and_return([build_dep, other_build_dep, Dependency.new(runtime_dep_formula.name)])

      expect(installer.expand_dependencies_for_formula(f).map(&:name)).not_to include(other_build_dep.name)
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

    it "keeps it if its upgrade has a bottle" do
      allow(installer).to receive(:install_bottle_for?).with(build_dep.to_formula, anything).and_return(true)
      allow(f).to receive(:deps).and_return([build_dep])

      expect(installer.expand_dependencies_for_formula(f)).to be_empty
    end

    it "upgrades it with a different compatibility_version if its upgrade has a bottle" do
      allow(installer).to receive(:install_bottle_for?).with(build_dep.to_formula, anything).and_return(true)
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
      let(:build_bottle) { true }

      include_examples "the old behaviour when building a bottle"

      it "upgrades the dependencies it was built against" do
        expect(installer.expand_dependencies_for_formula(f).map(&:name)).to include(runtime_dep_formula.name)
      end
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

    it "does not link by default when another @-versioned formula is installed" do
      other_version = formula "#{base_name}@2.0" do
        T.bind(self, T.class_of(Formula))
        url "foo-2.0"
        keg_only :versioned_formula
      end
      allow(other_version).to receive(:any_version_installed?).and_return(true)
      allow(keg_only_formula).to receive(:link_overwrite_formulae).and_return([other_version])

      fi = described_class.new(keg_only_formula)

      expect(fi.link_keg).to be false
    end

    it "does not link by default when the unversioned sibling is installed" do
      unversioned_formula = formula base_name do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
      allow(unversioned_formula).to receive(:any_version_installed?).and_return(true)
      allow(keg_only_formula).to receive(:link_overwrite_formulae).and_return([unversioned_formula])

      fi = described_class.new(keg_only_formula)

      expect(fi.link_keg).to be false
    end

    it "does not link by default when the unversioned sibling is keg-only" do
      unversioned_formula = formula base_name do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        keg_only "some reason"
      end
      allow(keg_only_formula).to receive(:link_overwrite_formulae).and_return([unversioned_formula])

      fi = described_class.new(keg_only_formula)

      expect(fi.link_keg).to be false
    end

    it "does not link by default when the -full variant is installed" do
      full_variant = formula "#{base_name}-full" do
        T.bind(self, T.class_of(Formula))
        url "foo-full-1.0"
        keg_only :versioned_formula
      end
      allow(full_variant).to receive(:any_version_installed?).and_return(true)
      allow(keg_only_formula).to receive(:link_overwrite_formulae).and_return([full_variant])

      fi = described_class.new(keg_only_formula)

      expect(fi.link_keg).to be false
    end

    it "does not link by default when the non-full variant is installed" do
      full_formula = formula "#{base_name}-full" do
        T.bind(self, T.class_of(Formula))
        url "foo-full-1.0"
        keg_only :versioned_formula
      end
      non_full_variant = formula base_name do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        keg_only :versioned_formula
      end
      allow(non_full_variant).to receive(:any_version_installed?).and_return(true)
      allow(full_formula).to receive_messages(any_version_installed?:  false,
                                              link_overwrite_formulae: [non_full_variant])

      fi = described_class.new(full_formula)

      expect(fi.link_keg).to be false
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

    it "only optlinks when default linking is disabled by an installed sibling" do
      installer = described_class.new(versioned_formula)

      expect(installer.link_keg).to be false
      expect(Homebrew::Unlink).not_to receive(:unlink_link_overwrite_formulae)
      expect(keg).to receive(:optlink).with(verbose: false, overwrite: false)
      expect(keg).not_to receive(:link)

      installer.link(keg)
    end

    it "unlinks siblings before linking when explicitly requested" do
      allow(described_class).to receive(:locked).and_return([other_version])
      installer = described_class.new(versioned_formula, link_keg: true)

      expect(installer.link_keg).to be true
      expect(Homebrew::Unlink).to receive(:unlink_link_overwrite_formulae).with(versioned_formula,
                                                                                locked_formulae: [other_version],
                                                                                verbose:         false).ordered
      expect(keg).to receive(:link).with(verbose: false, overwrite: false).ordered

      installer.link(keg)
    end

    context "with a linked sibling" do
      let(:keg) { Keg.new(versioned_formula.prefix) }

      before do
        [versioned_formula, other_version].each do |formula|
          formula.bin.mkpath
          (formula.bin/"foo").write("foo")
        end
        Keg.new(other_version.prefix).link
      end

      after { [versioned_formula, other_version].each(&:unlock) }

      it "unlinks the sibling without releasing its installer lock" do
        [versioned_formula, other_version].each(&:lock)
        allow(described_class).to receive(:locked).and_return([versioned_formula, other_version])

        described_class.new(versioned_formula, link_keg: true).link(keg)

        expect(other_version).not_to be_linked
        expect(keg).to be_linked
        expect do
          FormulaLock.new(other_version.name).with_lock { raise "Installer lock was released" }
        end.to raise_error(OperationInProgressError)
      end

      it "rejects a sibling lock not held by the installer" do
        [versioned_formula, other_version].each(&:lock)
        allow(described_class).to receive(:locked).and_return([versioned_formula])

        expect do
          described_class.new(versioned_formula, link_keg: true).link(keg)
        end.to raise_error(OperationInProgressError)
      end

      it "clears partially acquired locks before a later link attempt" do
        installer_class = Class.new(described_class)
        dependency = Dependency.new(other_version.name)
        allow(dependency).to receive(:to_formula).and_return(other_version)
        allow(versioned_formula).to receive(:recursive_dependencies).and_return([dependency])

        FormulaLock.new(other_version.name).with_lock do
          expect do
            installer_class.new(versioned_formula, link_keg: true).install
          end.to raise_error(OperationInProgressError)
          expect(installer_class.locked).to be_empty
          expect do
            FormulaLock.new(versioned_formula.name).with_lock { nil }
          end.not_to raise_error
          expect do
            installer_class.new(versioned_formula, link_keg: true).link(keg)
          end.to raise_error(OperationInProgressError)
          expect(other_version).to be_linked
        end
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
    it "ignores removed dependencies from an installed version when pouring a bottle" do
      f = TestballBottle.new
      (f.prefix("0.0")/"bin").mkpath
      tab = Tab.empty
      tab.tabfile = f.prefix("0.0")/AbstractTab::FILENAME
      tab.runtime_dependencies = [{ "full_name" => "removed-dependency" }]
      tab.write
      installer = described_class.new(f)
      allow(installer).to receive(:pour_bottle?).and_return(true)

      expect { installer.check_install_sanity }.not_to raise_error
    end

    it "checks current dependencies when the installed bottle had none" do
      dependency = formula "current-dependency" do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/current-dependency-1.0.tar.gz"
      end
      stub_formula_loader dependency
      allow(dependency).to receive(:pinned?).and_return(true)
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/testball-1.0.tar.gz"
        depends_on "current-dependency"
      end
      (f.prefix("0.0")/"bin").mkpath
      tab = Tab.empty
      tab.tabfile = f.prefix("0.0")/AbstractTab::FILENAME
      tab.runtime_dependencies = []
      tab.write
      installer = described_class.new(f)
      allow(installer).to receive(:pour_bottle?).and_return(true)

      expect { installer.check_install_sanity }
        .to raise_error(CannotInstallFormulaError, /brew unpin current-dependency/)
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

    it "allows reinstalling an explicitly requested formula without a bottle" do
      installer = described_class.new(Testball.new, installed_on_request: true, ignore_deps: true)
      allow(Homebrew).to receive(:default_prefix?).and_return(true)
      allow(Homebrew::EnvConfig).to receive(:developer?).and_return(false)
      allow(Hardware::CPU).to receive(:arm?).and_return(true)
      allow(installer.formula).to receive_messages(tap: CoreTap.instance, any_version_installed?: true)
      allow(installer).to receive(:pour_bottle?).and_return(false)

      expect { installer.check_install_sanity }.not_to raise_error
    end

    it "raises on direct cyclic dependency" do
      ENV["HOMEBREW_DEVELOPER"] = "1"

      dep_name = "homebrew-test-cyclic"
      dep_path = CoreTap.instance.new_formula_path(dep_name)
      dep_path.write <<~RUBY
        class #{Formulary.class_s(dep_name)} < Formula
          url "foo"
          version "0.1"
          depends_on "#{dep_name}"
        end
      RUBY
      f = Formulary.factory(dep_name)

      fi = described_class.new(f)

      expect do
        fi.check_install_sanity
      end.to raise_error(CannotInstallFormulaError)
    end

    it "raises on indirect cyclic dependency" do
      ENV["HOMEBREW_DEVELOPER"] = "1"

      formula1_name = "homebrew-test-formula1"
      formula2_name = "homebrew-test-formula2"
      formula1_path = CoreTap.instance.new_formula_path(formula1_name)
      formula1_path.write <<~RUBY
        class #{Formulary.class_s(formula1_name)} < Formula
          url "foo"
          version "0.1"
          depends_on "#{formula2_name}"
        end
      RUBY
      formula1 = Formulary.factory(formula1_name)

      formula2_path = CoreTap.instance.new_formula_path(formula2_name)
      formula2_path.write <<~RUBY
        class #{Formulary.class_s(formula2_name)} < Formula
          url "foo"
          version "0.1"
          depends_on "#{formula1_name}"
        end
      RUBY

      fi = described_class.new(formula1)

      expect do
        fi.check_install_sanity
      end.to raise_error(CannotInstallFormulaError)
    end

    it "raises on pinned dependency" do
      dep_name = "homebrew-test-dependency"
      dep_path = CoreTap.instance.new_formula_path(dep_name)
      dep_path.write <<~RUBY
        class #{Formulary.class_s(dep_name)} < Formula
          url "foo"
          version "0.2"
        end
      RUBY

      dependency = Formulary.factory(dep_name)

      dependent = formula do
        T.bind(self, T.class_of(Formula))
        url "foo"
        version "0.5"
        depends_on dependency.name.to_s
      end

      (dependency.prefix("0.1")/"bin"/"a").mkpath
      HOMEBREW_PINNED_KEGS.mkpath
      FileUtils.ln_s dependency.prefix("0.1"), HOMEBREW_PINNED_KEGS/dep_name

      dependency_keg = Keg.new(dependency.prefix("0.1"))
      dependency_keg.link

      expect(dependency_keg).to be_linked
      expect(dependency).to be_pinned

      fi = described_class.new(dependent)

      expect do
        fi.check_install_sanity
      end.to raise_error(CannotInstallFormulaError)
    end
  end

  describe "#forbidden_license_check" do
    it "raises on forbidden license on formula" do
      ENV["HOMEBREW_FORBIDDEN_LICENSES"] = "AGPL-3.0"

      f_name = "homebrew-forbidden-license"
      f_path = CoreTap.instance.new_formula_path(f_name)
      f_path.write <<~RUBY
        class #{Formulary.class_s(f_name)} < Formula
          url "foo"
          version "0.1"
          license "AGPL-3.0"
        end
      RUBY

      f = Formulary.factory(f_name)
      fi = described_class.new(f)

      expect do
        fi.forbidden_license_check
      end.to raise_error(CannotInstallFormulaError, /#{f_name}'s licenses are all forbidden/)
    end

    it "raises on forbidden license on formula with contact instructions" do
      ENV["HOMEBREW_FORBIDDEN_LICENSES"] = "AGPL-3.0"
      ENV["HOMEBREW_FORBIDDEN_OWNER"] = owner = "your dog"
      ENV["HOMEBREW_FORBIDDEN_OWNER_CONTACT"] = contact = "Woof loudly to get this unblocked."

      f_name = "homebrew-forbidden-license"
      f_path = CoreTap.instance.new_formula_path(f_name)
      f_path.write <<~RUBY
        class #{Formulary.class_s(f_name)} < Formula
          url "foo"
          version "0.1"
          license "AGPL-3.0"
        end
      RUBY

      f = Formulary.factory(f_name)
      fi = described_class.new(f)

      expect do
        fi.forbidden_license_check
      end.to raise_error(CannotInstallFormulaError, /#{owner}.+\n#{contact}/m)
    end

    it "raises on forbidden license on dependency" do
      ENV["HOMEBREW_FORBIDDEN_LICENSES"] = "GPL-3.0"

      dep_name = "homebrew-forbidden-dependency-license"
      dep_path = CoreTap.instance.new_formula_path(dep_name)
      dep_path.write <<~RUBY
        class #{Formulary.class_s(dep_name)} < Formula
          url "foo"
          version "0.1"
          license "GPL-3.0"
        end
      RUBY

      f_name = "homebrew-forbidden-dependent-license"
      f_path = CoreTap.instance.new_formula_path(f_name)
      f_path.write <<~RUBY
        class #{Formulary.class_s(f_name)} < Formula
          url "foo"
          version "0.1"
          depends_on "#{dep_name}"
        end
      RUBY

      f = Formulary.factory(f_name)
      fi = described_class.new(f)

      expect do
        fi.forbidden_license_check
      end.to raise_error(CannotInstallFormulaError, /dependency on #{dep_name} where all/)
    end

    it "raises on forbidden symbol license on formula" do
      ENV["HOMEBREW_FORBIDDEN_LICENSES"] = "public_domain"

      f_name = "homebrew-forbidden-license"
      f_path = CoreTap.instance.new_formula_path(f_name)
      f_path.write <<~RUBY
        class #{Formulary.class_s(f_name)} < Formula
          url "foo"
          version "0.1"
          license :public_domain
        end
      RUBY

      f = Formulary.factory(f_name)
      fi = described_class.new(f)

      expect do
        fi.forbidden_license_check
      end.to raise_error(CannotInstallFormulaError, /#{f_name}'s licenses are all forbidden/)
    end
  end

  describe "#forbidden_tap_check" do
    before do
      allow(Tap).to receive_messages(allowed_taps: allowed_taps_set, forbidden_taps: forbidden_taps_set)
      allow(Homebrew::Trust).to receive(:trusted_tap?).and_return(true)
    end

    let(:homebrew_forbidden) { Tap.fetch("homebrew/forbidden") }
    let(:allowed_third_party) { Tap.fetch("nothomebrew/allowed") }
    let(:disallowed_third_party) { Tap.fetch("nothomebrew/notallowed") }
    let(:allowed_taps_set) { [allowed_third_party.name] }
    let(:forbidden_taps_set) { [homebrew_forbidden.name] }

    it "raises on forbidden tap on formula" do
      f_tap = homebrew_forbidden
      f_name = "homebrew-forbidden-tap"
      f_path = homebrew_forbidden.new_formula_path(f_name)
      f_path.parent.mkpath
      f_path.write <<~RUBY
        class #{Formulary.class_s(f_name)} < Formula
          url "foo"
          version "0.1"
        end
      RUBY

      f = Formulary.factory("#{f_tap}/#{f_name}")
      fi = described_class.new(f)

      expect do
        fi.forbidden_tap_check
      end.to raise_error(CannotInstallFormulaError, /has the tap #{f_tap}/)
    ensure
      FileUtils.rm_r(f_path.parent.parent)
    end

    it "raises on not allowed third-party tap on formula" do
      f_tap = disallowed_third_party
      f_name = "homebrew-not-allowed-tap"
      f_path = disallowed_third_party.new_formula_path(f_name)
      f_path.parent.mkpath
      f_path.write <<~RUBY
        class #{Formulary.class_s(f_name)} < Formula
          url "foo"
          version "0.1"
        end
      RUBY

      f = Formulary.factory("#{f_tap}/#{f_name}")
      fi = described_class.new(f)

      expect do
        fi.forbidden_tap_check
      end.to raise_error(CannotInstallFormulaError, /has the tap #{f_tap}/)
    ensure
      FileUtils.rm_r(f_path.parent.parent.parent)
    end

    it "does not raise on allowed tap on formula" do
      f_tap = allowed_third_party
      f_name = "homebrew-allowed-tap"
      f_path = allowed_third_party.new_formula_path(f_name)
      f_path.parent.mkpath
      f_path.write <<~RUBY
        class #{Formulary.class_s(f_name)} < Formula
          url "foo"
          version "0.1"
        end
      RUBY

      f = Formulary.factory("#{f_tap}/#{f_name}")
      fi = described_class.new(f)

      expect { fi.forbidden_tap_check }.not_to raise_error
    ensure
      FileUtils.rm_r(f_path.parent.parent.parent)
    end

    it "raises on forbidden tap on dependency" do
      dep_tap = homebrew_forbidden
      dep_name = "homebrew-forbidden-dependency-tap"
      dep_path = homebrew_forbidden.new_formula_path(dep_name)
      dep_path.parent.mkpath
      dep_path.write <<~RUBY
        class #{Formulary.class_s(dep_name)} < Formula
          url "foo"
          version "0.1"
        end
      RUBY

      f_name = "homebrew-forbidden-dependent-tap"
      f_path = CoreTap.instance.new_formula_path(f_name)
      f_path.write <<~RUBY
        class #{Formulary.class_s(f_name)} < Formula
          url "foo"
          version "0.1"
          depends_on "#{dep_name}"
        end
      RUBY

      f = Formulary.factory(f_name)
      fi = described_class.new(f)

      expect do
        fi.forbidden_tap_check
      end.to raise_error(CannotInstallFormulaError, /from the #{dep_tap} tap but/)
    ensure
      FileUtils.rm_r(dep_path.parent.parent)
    end
  end

  describe "#forbidden_formula_check" do
    it "raises on forbidden formula" do
      ENV["HOMEBREW_FORBIDDEN_FORMULAE"] = f_name = "homebrew-forbidden-formula"
      f_path = CoreTap.instance.new_formula_path(f_name)
      f_path.write <<~RUBY
        class #{Formulary.class_s(f_name)} < Formula
          url "foo"
          version "0.1"
        end
      RUBY

      f = Formulary.factory(f_name)
      fi = described_class.new(f)

      expect do
        fi.forbidden_formula_check
      end.to raise_error(CannotInstallFormulaError, /#{f_name} was forbidden/)
    end

    it "raises on forbidden dependency" do
      ENV["HOMEBREW_FORBIDDEN_FORMULAE"] = dep_name = "homebrew-forbidden-dependency-formula"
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

      f = Formulary.factory(f_name)
      fi = described_class.new(f)

      expect do
        fi.forbidden_formula_check
      end.to raise_error(CannotInstallFormulaError, /#{dep_name} formula was forbidden/)
    end
  end

  describe "#prelude_fetch" do
    context "with an API-loaded bottled formula" do
      let(:deno_formula) do
        formula("deno") do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/deno-2.7.11.tar.gz"
        end
      end
      let(:formula_struct) do
        Homebrew::API::FormulaStruct.new(
          bottle_checksums:     [
            {
              cellar:                  :any_skip_relocation,
              Utils::Bottles.tag.to_sym => "d7b9f4e8bf83608b71fe958a99f19f2e5e68bb2582965d32e41759c24f1aef97",
            },
          ],
          bottle_present:       true,
          desc:                 "deno",
          homepage:             "https://brew.sh",
          license:              "MIT",
          ruby_source_checksum: "abc123",
          stable_present:       true,
          stable_version:       "2.7.11",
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

      it "uses API bottle metadata to enqueue the manifest and bottle" do
        expect(deno_formula).not_to receive(:bottle_for_tag)
        expect(deno_formula).not_to receive(:bottle)
        expect(installer.download_queue).to receive(:enqueue).with(an_instance_of(Resource::BottleManifest))
        expect(installer.download_queue).to receive(:enqueue)
          .with(an_instance_of(Bottle), check_attestation: false, stage: true)

        installer.prelude_fetch
      end

      it "associates an API bottle with its formula" do
        expect(installer.api_bottle&.resource&.owner).to eq(deno_formula)
      end

      it "enqueues only the bottle manifest when fetching metadata" do
        expect(installer.download_queue).to receive(:enqueue).with(an_instance_of(Resource::BottleManifest))

        installer.prelude_fetch(metadata_only: true)
      end

      it "enqueues the bottle without repeating metadata work after a metadata-only run" do
        expect(installer.download_queue).to receive(:enqueue).with(an_instance_of(Resource::BottleManifest)).once

        installer.prelude_fetch(metadata_only: true)

        expect(installer.download_queue).to receive(:enqueue)
          .with(an_instance_of(Bottle), check_attestation: false, stage: true)

        installer.prelude_fetch
      end
    end

    it "does not repeat source download prelude work" do
      f = formula("homebrew-prelude-fetch-once") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/prelude-fetch-once-0.1.tar.gz"
      end
      allow(f).to receive(:loaded_from_api?).and_return(true)
      fi = described_class.new(f, ignore_deps: true)
      fi.download_queue = instance_double(Homebrew::DownloadQueue)

      expect(Homebrew::API::Formula).to receive(:source_download)
        .with(f, download_queue: fi.download_queue, enqueue: true)
        .once

      fi.prelude_fetch
      fi.prelude_fetch
    end

    it "raises on forbidden formula tap before fetching the source from the API" do
      homebrew_forbidden = Tap.fetch("homebrew/forbidden")
      allow(Tap).to receive_messages(allowed_taps: [], forbidden_taps: [homebrew_forbidden.name])
      f_name = "homebrew-forbidden-fail-fast-tap"
      f_path = homebrew_forbidden.new_formula_path(f_name)
      f_path.parent.mkpath
      f_path.write <<~RUBY
        class #{Formulary.class_s(f_name)} < Formula
          url "foo"
          version "0.1"
        end
      RUBY

      f = Formulary.factory("#{homebrew_forbidden}/#{f_name}")
      allow(f).to receive(:loaded_from_api?).and_return(true)
      fi = described_class.new(f)

      expect(Homebrew::API::Formula).not_to receive(:source_download)

      expect { fi.prelude_fetch }.to raise_error(CannotInstallFormulaError, /has the tap #{homebrew_forbidden}/)
    ensure
      FileUtils.rm_r(f_path.parent.parent)
    end

    it "raises on forbidden formula before fetching the source from the API" do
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
      fi = described_class.new(f)

      expect(Homebrew::API::Formula).not_to receive(:source_download)

      expect { fi.prelude_fetch }.to raise_error(CannotInstallFormulaError, /was forbidden/)
    end
  end

  specify "install fails with BuildError when a system() call fails" do
    ENV["HOMEBREW_TEST_NO_EXIT_CLEANUP"] = "1"
    ENV["FAILBALL_BUILD_ERROR"] = "1"

    expect do
      temporary_install(Failball.new)
    end.to raise_error(BuildError)
  end

  specify "install fails with a RuntimeError when #install raises" do
    ENV["HOMEBREW_TEST_NO_EXIT_CLEANUP"] = "1"

    expect do
      temporary_install(Failball.new)
    end.to raise_error(RuntimeError)
  end

  describe "#caveats" do
    subject(:formula_installer) { described_class.new(Testball.new) }

    it "records caveats without printing them inline" do
      formula = Testball.new
      installer = described_class.new(formula, installed_on_request: true)
      caveats = instance_double(
        Caveats,
        caveats:               "Add testball to your PATH",
        completions_and_elisp: [],
        empty?:                false,
      )

      allow(Caveats).to receive(:new).with(formula).and_return(caveats)
      expect(Homebrew.messages).to receive(:record_caveats).with(formula.name, caveats)

      expect { installer.caveats }.not_to output.to_stdout
    end

    it "shows audit problems if HOMEBREW_DEVELOPER is set" do
      ENV["HOMEBREW_DEVELOPER"] = "1"
      with_env(HOMEBREW_NO_INSTALL_FROM_API: "1") do
        formula_installer.fetch
        formula_installer.install
      end
      expect(formula_installer).to receive(:audit_installed).and_call_original
      formula_installer.caveats
    end
  end

  describe "#install_service" do
    it "works if service is set" do
      formula = Testball.new
      service = Homebrew::Service.new(formula)
      launchd_service_path = formula.launchd_service_path
      service_path = formula.systemd_service_path
      formula.opt_prefix.mkpath

      expect(formula).to receive(:service?).and_return(true)
      expect(formula).to receive(:service).at_least(:once).and_return(service)
      expect(formula).to receive(:launchd_service_path).and_call_original
      expect(formula).to receive(:systemd_service_path).and_call_original

      expect(service).to receive(:timed?).and_return(false)
      expect(service).to receive(:command?).and_return(true)
      expect(service).to receive(:to_plist).and_return("plist")
      expect(service).to receive(:to_systemd_unit).and_return("unit")

      installer = described_class.new(formula)
      expect do
        installer.install_service
      end.not_to output(/Error: Failed to install service files/).to_stderr

      expect([
        launchd_service_path.basename.to_s,
        service_path.basename.to_s,
        launchd_service_path.exist?,
        service_path.exist?,
      ]).to eq(["sh.brew.testball.plist", "sh.brew.testball.service", true, true])
    end

    it "works if timed service is set" do
      formula = Testball.new
      service = Homebrew::Service.new(formula)
      launchd_service_path = formula.launchd_service_path
      service_path = formula.systemd_service_path
      timer_path = formula.systemd_timer_path
      formula.opt_prefix.mkpath

      expect(formula).to receive(:service?).and_return(true)
      expect(formula).to receive(:service).at_least(:once).and_return(service)
      expect(formula).to receive(:launchd_service_path).and_call_original
      expect(formula).to receive(:systemd_service_path).and_call_original
      expect(formula).to receive(:systemd_timer_path).and_call_original

      expect(service).to receive(:timed?).and_return(true)
      expect(service).to receive(:command?).and_return(true)
      expect(service).to receive(:to_plist).and_return("plist")
      expect(service).to receive(:to_systemd_unit).and_return("unit")
      expect(service).to receive(:to_systemd_timer).and_return("timer")

      installer = described_class.new(formula)
      expect do
        installer.install_service
      end.not_to output(/Error: Failed to install service files/).to_stderr

      expect([
        service_path.basename.to_s,
        timer_path.basename.to_s,
        launchd_service_path.exist?,
        service_path.exist?,
        timer_path.exist?,
      ]).to eq(["sh.brew.testball.service", "sh.brew.testball.timer", true, true, true])
    end

    it "returns without definition" do
      formula = Testball.new
      path = formula.launchd_service_path
      formula.opt_prefix.mkpath

      expect(formula).to receive(:service?).and_return(nil)
      expect(formula).not_to receive(:launchd_service_path)

      installer = described_class.new(formula)
      expect do
        installer.install_service
      end.not_to output(/Error: Failed to install service files/).to_stderr

      expect(path).not_to exist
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
    it "records source build options even if the build subprocess fails before install" do
      formula = Testball.new
      installer = described_class.new(formula, build_from_source_formulae: [formula.full_name], cc: "clang")
      error = BuildError.new(formula, "make", [], {})
      allow(Sandbox).to receive(:run_or_fork).and_raise(error)

      expect { installer.build }.to raise_error(BuildError)
      expect(formula.logged_build_options).to include("--build-from-source", "--cc=clang")
      expect(error.build_flags).to eq(formula.logged_build_options)
    end

    it "denies build writes to the temporary Cellar after granting the formula's var", :needs_macos do
      skip "Sandbox not available." unless Sandbox.available?
      skip "Nested sandboxing is not supported." if Sandbox.nested_sandbox?

      formula = Testball.new
      installer = described_class.new(formula)
      sandbox = Sandbox.new
      allow(Sandbox).to receive_messages(new: sandbox, use_for?: true)
      formula.var.mkpath
      HOMEBREW_TEMP_CELLAR.mkpath
      allow(installer).to receive(:build_args).and_return([
        "/bin/sh", "-c", 'printf allowed > "$1/allowed"; printf planted > "$2/planted" 2>/dev/null; exit 0',
        "sandbox-fixture", formula.var, HOMEBREW_TEMP_CELLAR
      ])
      allow(formula).to receive_messages(logs: mktmpdir, update_head_version: nil, prefix: mktmpdir,
                                         network_access_allowed?: true)
      allow(Keg).to receive(:new).and_return(instance_double(Keg, empty_installation?: false))

      installer.build
      written = [(formula.var/"allowed").exist?, (HOMEBREW_TEMP_CELLAR/"planted").exist?]
      FileUtils.rm_rf([formula.var/"allowed", HOMEBREW_TEMP_CELLAR])

      expect(written).to eq([true, false])
    end

    it "attempts source download when formula is loaded from API" do
      formula = Testball.new
      allow(formula).to receive(:loaded_from_api?).and_return(true)

      source_formula = Testball.new
      allow(source_formula).to receive(:loaded_from_api?).and_return(false)

      expect(Homebrew::API::Formula).to receive(:source_download_formula)
        .with(formula)
        .and_return(source_formula)

      installer = described_class.new(formula)

      # Stub out the actual build subprocess since we only care about the guard
      allow(installer).to receive(:build_argv).and_return([])
      allow(Sandbox).to receive(:run_or_fork)
      allow(source_formula).to receive_messages(logs: mktmpdir, update_head_version: nil, prefix: mktmpdir,
                                                network_access_allowed?: true)
      allow(Keg).to receive(:new).and_return(instance_double(Keg, empty_installation?: false))

      installer.build

      expect(installer.formula).to eq(source_formula)
    end

    it "builds offline in the fetch phase's staging directory when fetch is defined" do
      formula = formula("offline-build") do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"

        def fetch; end
      end
      installer = described_class.new(formula)
      sandbox = instance_double(Sandbox).as_null_object

      allow(formula).to receive(:logs).and_return(mktmpdir)
      allow(Sandbox).to receive_messages(new: sandbox, use_for?: true)
      expect(installer).to receive(:run_fetch) do |staging_path:|
        expect(staging_path).to be_a_directory
      end
      expect(sandbox).to receive(:allow_write_system_temp).ordered
      expect(sandbox).not_to receive(:allow_write_temp_and_cache)
      expect(sandbox).not_to receive(:allow_write_path).with(HOMEBREW_CACHE)
      expect(sandbox).to receive(:deny_all_network).ordered
      expect(sandbox).to receive(:protect_homebrew_state).ordered
      expect(sandbox).to receive(:run) do
        staging_path = Pathname(ENV.fetch("HOMEBREW_BUILD_STAGING_PATH"))
        expect(staging_path).to be_a_directory
        FileUtils.rm_r(staging_path)
        (formula.prefix/"bin").mkpath
        (formula.prefix/"bin/foo").write ""
      end

      installer.build
    end

    it "raises when formula is loaded from API and source download fails" do
      formula = Testball.new
      allow(formula).to receive(:loaded_from_api?).and_return(true)

      expect(Homebrew::API::Formula).to receive(:source_download_formula)
        .with(formula)
        .and_raise(CannotInstallFormulaError, "source code not found")

      installer = described_class.new(formula)

      expect do
        installer.build
      end.to raise_error(CannotInstallFormulaError, /source code not found/)
    end

    it "exposes local formula and trust paths to the sandbox" do
      formula_path = mktmpdir/"homebrew-local-formula.rb"
      FileUtils.touch formula_path
      formula = formula("homebrew-local-formula", path: formula_path) do
        T.bind(self, T.class_of(Formula))
        url "foo"
        version "1.0"
      end
      installer = described_class.new(formula)
      sandbox = instance_double(Sandbox)

      allow(installer).to receive(:build_argv).and_return([])
      allow(Sandbox).to receive_messages(available?: true, avoid_nested_sandboxing?: false, new: sandbox)
      allow(sandbox).to receive_messages(record_log: nil, allow_read_if_exists: nil, allow_write_temp_and_cache: nil,
                                         allow_write_log: nil, allow_cvs: nil, allow_fossil: nil,
                                         allow_write_xcode: nil, allow_write_cellar: nil, deny_read_home: nil,
                                         protect_homebrew_state: nil, run: nil)
      allow(formula).to receive_messages(logs: mktmpdir, update_head_version: nil, prefix: mktmpdir,
                                         network_access_allowed?: true)
      allow(Keg).to receive(:new).and_return(instance_double(Keg, empty_installation?: false))

      expect(sandbox).to receive(:allow_read_if_exists).with(path: formula_path).ordered
      expect(sandbox).to receive(:allow_read_if_exists).with(path: Homebrew::Trust.trust_file).ordered

      installer.build
    end
  end

  describe "#fetch_dependencies" do
    it "lists the dependencies' bottle attestations before fetching them" do
      dependency = formula("dependency") { url "foo-1.0" }
      stub_formula_loader(dependency)
      installer = described_class.new(formula("dependent") { url "foo-1.0" })
      allow(installer).to receive(:compute_dependencies).and_return([Dependency.new("dependency")])
      calls = []
      allow(Homebrew::Attestation).to receive(:prefetch) { |formulae| calls << [:prefetch, formulae] }
      allow(installer).to receive(:fetch_dependency) { |dep| calls << [:fetch_dependency, dep.name] }

      installer.fetch_dependencies

      expect(calls).to eq([[:prefetch, [dependency]], [:fetch_dependency, "dependency"]])
    end
  end
end
