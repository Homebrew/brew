# typed: true
# frozen_string_literal: true

require "cask/installer"
require "install"

RSpec.describe Cask::Installer, :cask do
  def rmdir_directory = Pathname("#{TEST_TMPDIR}/rmdir_app_directory")

  def stub_dmg_extraction
    allow(UnpackStrategy::Dmg).to receive(:can_extract?).and_return(true)
    allow_any_instance_of(UnpackStrategy::Dmg).to receive(:extract_nestedly) do |_strategy, to:, **|
      to.mkpath
      yield to
    end
  end

  describe "#start_upgrade" do
    let(:cask) { Cask::CaskLoader.from_path(cask_path("local-caffeine")) }

    let!(:installer) { described_class.new(cask, command: NeverSudoSystemCommand) }

    before do
      app = cask.artifacts.grep(Cask::Artifact::App).fetch(0)
      app.target.mkpath
      allow(OnSystem).to receive(:os_condition_met?).with(:ventura, :or_newer).and_return(true)
      allow(app.target).to receive(:owned?).and_return(false)
      allow(Cask::Quarantine).to receive(:app_management_permissions_granted?)
        .with(app: app.target, command: NeverSudoSystemCommand)
        .and_return(false)
    end

    it "checks App Management access for apps owned by another user before uninstalling artifacts",
       :aggregate_failures do
      expect(installer).not_to receive(:uninstall_artifacts)
      expect { installer.start_upgrade(successor: cask) }
        .to raise_error(Cask::CaskError, /System Settings → Privacy & Security → App Management/)
    end
  end

  describe "#check_deprecate_disable" do
    test_each([[:deprecate!, :disable!], [:disable!, :deprecate!]]) do |first, second|
      context "with #{first} before #{second}" do
        let(:installer) do
          cask = Cask::Cask.new("scheduled") do
            stanzas = {
              deprecate!: { date: "2020-01-01", because: :unmaintained, replacement_formula: "foo" },
              disable!:   { date: "2021-01-01", because: :discontinued, replacement_cask: "bar" },
            }
            T.cast([first, second], T::Array[Symbol]).each { |stanza| public_send(stanza, **stanzas.fetch(stanza)) }
          end
          described_class.new(cask)
        end

        it "allows installation silently before the deprecation date" do
          allow(Date).to receive(:today).and_return(Date.new(2019, 12, 31))
          expect { installer.check_deprecate_disable }.not_to output.to_stderr
        end

        it "warns with the deprecation reason and replacement on the deprecation date" do
          allow(Date).to receive(:today).and_return(Date.new(2020, 1, 1))
          expect { installer.check_deprecate_disable }.to output(<<~EOS).to_stderr
            Warning: scheduled has been deprecated because it is not maintained upstream. It will be disabled on 2021-01-01.
            Replacement:
              brew install --formula foo
          EOS
        end

        it "refuses installation with the disable reason and replacement on the disable date" do
          allow(Date).to receive(:today).and_return(Date.new(2021, 1, 1))
          expect { installer.check_deprecate_disable }.to raise_error(Cask::CaskCannotBeInstalledError, <<~EOS)
            disabled because it is discontinued upstream. It was disabled on 2021-01-01.
            Replacement:
              brew install --cask bar
          EOS
        end
      end
    end
  end

  describe "#extract_primary_container" do
    let(:cask) { Cask::CaskLoader.from_path(cask_path("local-caffeine")) }

    let(:installer) { described_class.new(cask, verify_download_integrity: false) }

    let(:download) { instance_double(Cask::Download) }

    let(:downloaded_path) { Pathname("/path/to/downloaded/cask") }

    before { allow(installer).to receive(:downloader).and_return(download) }

    it "respects the installer's download integrity setting", :aggregate_failures do
      expect(download).to receive(:fetch).with(quiet: true, verify_download_integrity: false, timeout: nil)
                                         .and_return(downloaded_path)
      expect(download).to receive(:extract_primary_container).with(to: cask.staged_path, verbose: false)

      installer.extract_primary_container

      expect(cask.download).to eq(downloaded_path)
    end
  end

  describe "#write_tab", :every_os do
    sig { params(type: Symbol, archive: String, executable: Pathname).returns(T.nilable(T::Array[String])) }
    def recorded_dependencies(type, archive, executable)
      write_test_file(executable, "").chmod 0755
      ENV["PATH"] = "#{executable.dirname}:#{ENV.fetch("PATH")}"
      cask = Cask::Cask.new("tool") do
        version "1"
        url "https://example.org/download"
        container type: type
      end
      cask.download = TEST_FIXTURE_DIR/archive
      cask.metadata_main_container_path.mkpath
      installer = described_class.new(cask)
      allow(installer).to receive(:extract_primary_container)

      expect(installer.primary_container.dependencies).to be_empty
      installer.stage
      installer.write_tab(installed_on_request: true)
      Cask::Tab.clear_cache
      cask.tab.unpack_dependencies
    end

    test_each([
      ["unzip", "unzip", :zip, "cask/caffeine.zip"],
      ["xz", "xz", :tar, "cask/container.xz"],
      ["xz", "lzma", :tar, "cask/container.lzma"],
      ["lzip", "lzip", :tar, "test.lz"],
      ["bzip2", "bzip2", :tar, "cask/container.bz2"],
    ]) do |name, command, type, archive|
      it "records Homebrew's #{name} only when the container needs its #{command} command" do
        native_tar = OS.mac? && type == :tar
        expect(recorded_dependencies(type, archive, Utils::Path.formula_opt_bin(name)/command))
          .to eq(native_tar ? [] : [name])
      end

      it "does not record a dependency when the system provides #{command}" do
        expect(recorded_dependencies(type, archive, mktmpdir/command)).to be_empty
      end
    end
  end

  describe "#save_caskfile" do
    def saved_caskfile(cask)
      cask.installed_caskfile || raise("Expected installed cask metadata")
    end

    it "stores casks loaded from Ruby source as JSON metadata" do
      cask = Cask::CaskLoader.from_path(cask_path("local-caffeine"))

      described_class.new(cask).save_caskfile
      Cask::Tab.create(cask).write
      installed_caskfile = saved_caskfile(cask)

      expect([
        installed_caskfile.basename.to_s,
        Cask::CaskLoader.load_from_installed_caskfile(installed_caskfile).token,
        JSON.parse(installed_caskfile.read).keys.sort,
      ]).to eq(["local-caffeine.json", "local-caffeine", []])
    end

    context "with URL only_path metadata" do
      let(:cask) do
        Cask::Cask.new("only-path", source: "{}") do
          version "1.0"
          sha256 :no_check
          url "https://example.com/only-path.git", only_path: "nested"
          app "Only Path.app"
        end
      end

      it "stores the information needed to reconstruct artifact sources" do
        described_class.new(cask).save_caskfile
        Cask::Tab.create(cask).write

        installed_caskfile = saved_caskfile(cask)
        loaded_cask = Cask::CaskLoader.load_from_installed_caskfile(installed_caskfile)
        expect([
          JSON.parse(installed_caskfile.read).keys.sort,
          loaded_cask.artifacts.grep(Cask::Artifact::App).first&.source,
        ]).to eq([
          %w[url_specs],
          Cask::Caskroom.path/"only-path/1.0/nested/Only Path.app",
        ])
      end
    end

    context "with legacy install flight blocks" do
      let(:cask) { Cask::CaskLoader.from_path(cask_path("many-artifacts")) }

      before do
        ENV["HOMEBREW_DEVELOPER"] = nil
        Homebrew.raise_deprecation_exceptions = false

        cask.artifacts.keep_if do |artifact|
          artifact.respond_to?(:directives) &&
            artifact.directives.keys.intersect?([:preflight, :postflight])
        end
      end

      it "strips the blocks and records empty artifacts in JSON metadata" do
        described_class.new(cask).save_caskfile
        installed_caskfile = saved_caskfile(cask)

        expect(JSON.parse(installed_caskfile.read)).to eq({ "artifacts" => [] })
      end
    end

    it "stores intentional empty artifacts in JSON metadata" do
      cask = Cask::CaskLoader.from_path(cask_path("stage-only"))

      described_class.new(cask).save_caskfile
      installed_caskfile = saved_caskfile(cask)

      expect(JSON.parse(installed_caskfile.read)).to eq({ "artifacts" => [] })
    end

    it "stores legacy uninstall flight block casks as Ruby metadata" do
      ENV["HOMEBREW_DEVELOPER"] = nil
      Homebrew.raise_deprecation_exceptions = false
      cask = Cask::CaskLoader.from_path(cask_path("many-artifacts"))

      described_class.new(cask).save_caskfile
      installed_caskfile = saved_caskfile(cask)

      expect([
        installed_caskfile.basename.to_s,
        Cask::CaskLoader.load_from_installed_caskfile(installed_caskfile).uninstall_flight_blocks?,
      ]).to eq(["many-artifacts.rb", true])
    end

    context "with a cask loaded from the internal API" do
      let(:cask) do
        Cask::Cask.new(
          "api-cask",
          source:                   "{}",
          loaded_from_api:          true,
          loaded_from_internal_api: true,
          api_source:               {
            "homepage"      => "https://example.com/api-cask",
            "names"         => ["API Cask"],
            "raw_artifacts" => [[":app", ["API Cask.app"]]],
            "sha256"        => "no_check",
            "url_args"      => ["https://example.com/api-cask.zip"],
            "version"       => "1.0",
          },
        ) do
          version "1.0"
          sha256 :no_check
          url "https://example.com/api-cask.zip"
          name "API Cask"
          homepage "https://example.com/api-cask"
          app "API Cask.app"
        end
      end

      it "stores casks loaded from the internal API as JSON metadata" do
        described_class.new(cask).save_caskfile
        Cask::Tab.create(cask).write

        installed_caskfile = saved_caskfile(cask)
        loaded_cask = Cask::CaskLoader.load_from_installed_caskfile(installed_caskfile)
        expect([
          installed_caskfile.basename.to_s,
          loaded_cask.token,
          loaded_cask.loaded_from_internal_api?,
          JSON.parse(installed_caskfile.read).keys.sort,
        ]).to eq(["api-cask.json", "api-cask", false, []])
      end
    end
  end

  describe "#uninstall" do
    it "does not uninstall artifacts during a dry run", :aggregate_failures do
      cask = Cask::CaskLoader.from_path(cask_path("local-caffeine"))
      installer = described_class.new(cask)

      expect(installer).not_to receive(:uninstall_artifacts)
      expect { installer.uninstall(dry_run: true) }
        .to output("Would uninstall Cask local-caffeine\n").to_stdout
    end

    context "when the installed caskfile is invalid JSON and its artifacts cannot be recovered" do
      let(:cask) { Cask::Cask.new("local-caffeine") }

      before do
        InstallHelper.stub_cask_installation(Cask::CaskLoader.from_path(cask_path("local-caffeine")))
        cask.installed_caskfile&.write("not json")
        allow(Cask::CaskLoader).to receive(:recover_from_installed_caskfile)
      end

      test_each([:uninstall, :zap]) do |method|
        it "warns on #{method}" do
          expect { described_class.new(cask).public_send(method) }
            .to output(/No uninstall artifact metadata/).to_stderr
        end
      end

      it "warns for a legacy `.internal.json` caskfile" do
        caskfile = cask.installed_caskfile
        caskfile&.rename(caskfile.sub_ext(".internal.json"))

        expect { described_class.new(cask).uninstall }.to output(/No uninstall artifact metadata/).to_stderr
      end
    end
  end

  describe "#prelude", :needs_macos do
    it "resolves the system languages before any other cask work" do
      caffeine = Cask::CaskLoader.from_path(cask_path("local-caffeine"))
      installer = described_class.new(caffeine)

      call_order = []
      allow(MacOS).to receive(:languages) do
        call_order << :languages
        ["en-US"]
      end
      allow(installer).to receive(:check_requirements) { call_order << :requirements }

      installer.prelude

      expect([call_order.first, call_order]).to match([:languages, include(:requirements)])
    end
  end

  describe "install" do
    it "resolves the system languages before installing artifacts", :needs_macos do
      caffeine = Cask::CaskLoader.from_path(cask_path("local-caffeine"))

      call_order = []
      allow(MacOS).to receive(:languages) do
        call_order << :languages
        ["en-US"]
      end
      allow_any_instance_of(Cask::Artifact::App).to receive(:install_phase) { call_order << :install_phase }

      described_class.new(caffeine).install

      expect([call_order.first, call_order]).to match([:languages, include(:install_phase)])
    end

    it "downloads and installs a nice fresh Cask" do
      caffeine = Cask::CaskLoader.from_path(cask_path("local-caffeine"))

      described_class.new(caffeine).install

      expect([
        Cask::Caskroom.path.join("local-caffeine", caffeine.version.to_s),
        Pathname(caffeine.config.appdir).join("Caffeine.app"),
      ]).to all(be_a_directory)
    end

    it "refuses a Cask whose conflict was installed after its downloads were enqueued" do
      installer = described_class.new(Cask::CaskLoader.from_path(cask_path("with-conflicts-with")),
                                      download_queue: instance_double(Homebrew::DownloadQueue, enqueue: nil))
      installer.enqueue_downloads
      described_class.new(Cask::CaskLoader.from_path(cask_path("local-caffeine"))).install

      expect { installer.install }.to raise_error(Cask::CaskConflictError)
    end

    it "works with HFS+ dmg-based Casks", :aggregate_failures do
      asset = Cask::CaskLoader.from_path(cask_path("container-dmg"))
      stub_dmg_extraction { |path| FileUtils.touch path/"container" }

      described_class.new(asset).install

      expect(Cask::Caskroom.path.join("container-dmg", asset.version.to_s)).to be_a_directory
      expect(Pathname(asset.config.appdir).join("container")).to be_a_file
    end

    it "works with tar-gz-based Casks", :aggregate_failures do
      asset = Cask::CaskLoader.from_path(cask_path("container-tar-gz"))

      described_class.new(asset).install

      expect(Cask::Caskroom.path.join("container-tar-gz", asset.version.to_s)).to be_a_directory
      expect(Pathname(asset.config.appdir).join("container")).to be_a_file
    end

    context "with a xar-based cask" do
      before do
        unless which("xar")
          allow_any_instance_of(UnpackStrategy::Xar).to receive(:extract_to_dir) do |_strategy, unpack_dir, **|
            FileUtils.touch unpack_dir/"container"
          end
        end

        ENV["HOMEBREW_DEVELOPER"] = nil
        Homebrew.raise_deprecation_exceptions = false
      end

      it "installs the cask", :aggregate_failures do
        asset = Cask::CaskLoader.from_path(cask_path("container-xar"))

        described_class.new(asset).install

        expect(Cask::Caskroom.path.join("container-xar", asset.version.to_s)).to be_a_directory
        expect(Pathname(asset.config.appdir).join("container")).to be_a_file
      end
    end

    context "with a pure bzip2-based cask" do
      let!(:asset) { Cask::CaskLoader.from_path(cask_path("container-bzip2")) }

      before do
        # The bzip2 container depends on the `bzip2` formula via its unpack
        # strategy. Exercise dependency resolution without pouring a real
        # bottle (and flaking on its GitHub Packages manifest).
        allow_any_instance_of(Formula).to receive(:any_version_installed?).and_return(false)
        allow(Homebrew::Install).to receive(:fetch_formulae) { |installers| installers }
        allow_any_instance_of(FormulaInstaller).to receive(:install)
        allow_any_instance_of(FormulaInstaller).to receive(:finish)
      end

      it "installs the cask", :aggregate_failures do
        described_class.new(asset).install

        expect(Cask::Caskroom.path.join("container-bzip2", asset.version.to_s)).to be_a_directory
        expect(Pathname(asset.config.appdir).join("container")).to be_a_file
      end

      it "records the unpack dependency separately from runtime dependencies", :aggregate_failures do
        described_class.new(asset).install

        Cask::Tab.clear_cache
        expect(asset.tab.unpack_dependencies).to eq(["bzip2"])
        expect(asset.tab.runtime_dependencies).to be_empty
      end

      it "records the extractor when installed as a dependency" do
        described_class.new(asset, top_level: false).install

        Cask::Tab.clear_cache
        expect(asset.tab.unpack_dependencies).to eq(["bzip2"])
      end
    end

    it "works with pure gzip-based Casks", :aggregate_failures do
      asset = Cask::CaskLoader.from_path(cask_path("container-gzip"))

      described_class.new(asset).install

      expect(Cask::Caskroom.path.join("container-gzip", asset.version.to_s)).to be_a_directory
      expect(Pathname(asset.config.appdir).join("container")).to be_a_file
    end

    it "blows up on a bad checksum" do
      bad_checksum = Cask::CaskLoader.from_path(cask_path("bad-checksum"))
      expect do
        described_class.new(bad_checksum).install
      end.to raise_error(ChecksumMismatchError)
    end

    it "blows up on a missing checksum" do
      missing_checksum = Cask::CaskLoader.from_path(cask_path("missing-checksum"))
      expect do
        described_class.new(missing_checksum).install
      end.to output(/Cannot verify integrity/).to_stderr
    end

    it "installs fine if sha256 :no_check is used" do
      no_checksum = Cask::CaskLoader.from_path(cask_path("no-checksum"))

      described_class.new(no_checksum).install

      expect(no_checksum).to be_installed
    end

    it "fails to install if sha256 :no_check is used with --require-sha" do
      no_checksum = Cask::CaskLoader.from_path(cask_path("no-checksum"))
      expect do
        described_class.new(no_checksum, require_sha: true).install
      end.to raise_error(/--require-sha/)
    end

    it "names the cask when Linux is required", :needs_macos do
      linux_cask = Cask::CaskLoader.load("with-depends-on-linux-bare")
      expect do
        described_class.new(linux_cask).check_stanza_os_requirements
      end.to raise_error(Cask::CaskError, "with-depends-on-linux-bare: This cask requires Linux.")
    end

    context "when the macOS requirement is not satisfied" do
      let(:macos_cask) { Cask::CaskLoader.load("with-depends-on-macos-failure") }

      it "names the cask", :needs_macos do
        allow(macos_cask.depends_on.maximum_macos).to receive(:satisfied?).and_return(false)
        expect { described_class.new(macos_cask).check_macos_requirements }.to raise_error(
          Cask::CaskError,
          "with-depends-on-macos-failure: This cask does not run on macOS versions newer than Monterey.",
        )
      end
    end

    it "names the cask when the architecture is not supported" do
      arch_cask = Cask::CaskLoader.load("with-depends-on-arch")
      allow(Hardware::CPU).to receive(:type).and_return(:ppc)
      expect do
        described_class.new(arch_cask).check_arch_requirements
      end.to raise_error(Cask::CaskError, /\Awith-depends-on-arch: This cask depends on hardware architecture/)
    end

    test_each([[:macos, "macOS"], [:linux, "Linux"]]) do |os, os_name|
      context "for #{os} with nothing to install" do
        let(:no_artifacts_cask) do
          Cask::Cask.new("with-no-artifacts", loaded_from_api: true) do
            version "1.0"
            sha256 :no_check
            url "https://brew.sh/x.zip"
          end
        end

        before { Homebrew::SimulateSystem.os = os }

        it "names the cask" do
          expect { described_class.new(no_artifacts_cask).check_supported_system }
            .to raise_error(Cask::CaskError, "with-no-artifacts: This cask is not available on #{os_name}.")
        end
      end

      context "for #{os} with uninstall-only artifacts" do
        let(:zap_only_cask) do
          Cask::Cask.new("with-zap-only", loaded_from_api: true) do
            version "1.0"
            sha256 :no_check
            url "https://brew.sh/x.zip"
            zap trash: "~/Library/Caches/brew-test"
          end
        end

        before { Homebrew::SimulateSystem.os = os }

        it "treats the cask as having nothing to install" do
          expect { described_class.new(zap_only_cask).check_supported_system }
            .to raise_error(Cask::CaskError, "with-zap-only: This cask is not available on #{os_name}.")
        end
      end
    end

    context "with a stage_only cask" do
      let(:stage_only_cask) do
        Cask::Cask.new("with-stage-only", loaded_from_api: true) do
          version "1.0"
          sha256 :no_check
          url "https://brew.sh/x.zip"
          stage_only true
        end
      end

      it "does not report that there is nothing to install" do
        expect { described_class.new(stage_only_cask).check_supported_system }.not_to raise_error
      end
    end

    it "rejects sha256 :no_check with explicit --require-sha and --force" do
      no_checksum = Cask::CaskLoader.from_path(cask_path("no-checksum"))

      expect do
        described_class.new(no_checksum, require_sha: true, force: true).install
      end.to raise_error(/--require-sha/)
    end

    context "without printing them inline" do
      let(:with_caveats) { Cask::CaskLoader.from_path(cask_path("with-caveats")) }

      before do
        allow(with_caveats).to receive(:supports_linux?).and_return(true)
        allow(with_caveats.depends_on.macos).to receive(:satisfied?).and_return(true)
      end

      it "records caveats", :aggregate_failures do
        expect(Homebrew.messages).to receive(:record_caveats).with(with_caveats.token, with_caveats.caveats)
        expect(described_class).not_to receive(:caveats)

        expect { described_class.new(with_caveats).install }
          .not_to output(/Here are some things you might want to know/).to_stdout

        expect(with_caveats).to be_installed
      end
    end

    it "prints installer :manual instructions when present", :aggregate_failures do
      with_installer_manual = Cask::CaskLoader.from_path(cask_path("with-installer-manual"))

      expect { described_class.new(with_installer_manual).install }.to output(
        <<~EOS,
          ==> Downloading file://#{HOMEBREW_LIBRARY_PATH}/test/support/fixtures/cask/caffeine.zip
          ==> Installing Cask with-installer-manual
          Cask with-installer-manual only provides a manual installer. To run it and complete the installation:
            open #{with_installer_manual.staged_path.join("Caffeine.app")}
          🍺  with-installer-manual was successfully installed.
        EOS
      ).to_stdout

      expect(with_installer_manual).to be_installed
    end

    it "does not extract __MACOSX directories from zips" do
      with_macosx_dir = Cask::CaskLoader.from_path(cask_path("with-macosx-dir"))

      described_class.new(with_macosx_dir).install

      expect(with_macosx_dir.staged_path.join("__MACOSX")).not_to be_a_directory
    end

    it "allows already-installed Casks which auto-update to be installed if force is provided", :aggregate_failures do
      with_auto_updates = Cask::CaskLoader.from_path(cask_path("auto-updates"))

      expect(with_auto_updates).not_to be_installed

      described_class.new(with_auto_updates).install

      expect { described_class.new(with_auto_updates, force: true).install }.not_to raise_error
    end

    it "does not record the versions of an adopted self-updating app" do
      auto_updates = Cask::CaskLoader.from_path(cask_path("auto-updates"))
      stub_cask_bundle_version(auto_updates.config.appdir/"MyFancyApp.app", short_version:  "3.0",
                                                                            bundle_version: "300")

      described_class.new(auto_updates, adopt: true).install

      expect(auto_updates.tab.source).not_to include("bundle_short_version", "bundle_version")
    end

    it "allows already-installed Casks to be installed if force is provided", :aggregate_failures do
      transmission = Cask::CaskLoader.from_path(cask_path("local-transmission-zip"))

      expect(transmission).not_to be_installed

      described_class.new(transmission).install

      expect { described_class.new(transmission, force: true).install }.not_to raise_error
    end

    it "installs a cask from a dmg file", :aggregate_failures, :needs_macos do
      transmission = Cask::CaskLoader.from_path(cask_path("local-transmission"))
      stub_dmg_extraction { |path| (path/"Transmission.app").mkpath }

      expect(transmission).not_to be_installed

      described_class.new(transmission).install

      expect(transmission).to be_installed
    end

    it "works naked-pkg-based Casks" do
      naked_pkg = Cask::CaskLoader.from_path(cask_path("container-pkg"))

      described_class.new(naked_pkg).install

      expect(Cask::Caskroom.path.join("container-pkg", naked_pkg.version.to_s, "container.pkg")).to be_a_file
    end

    it "works properly with an overridden container :type" do
      naked_executable = Cask::CaskLoader.from_path(cask_path("naked-executable"))

      described_class.new(naked_executable).install

      expect(Cask::Caskroom.path.join("naked-executable", naked_executable.version.to_s,
                                      "naked_executable")).to be_a_file
    end

    it "works fine with a nested container" do
      nested_app = Cask::CaskLoader.from_path(cask_path("nested-app"))

      described_class.new(nested_app).install

      expect(Pathname(nested_app.config.appdir).join("MyNestedApp.app")).to be_a_directory
    end

    it "generates and finds a timestamped metadata directory for an installed Cask" do
      caffeine = Cask::CaskLoader.from_path(cask_path("local-caffeine"))

      described_class.new(caffeine).install

      m_path = caffeine.metadata_timestamped_path(timestamp: :now, create: true)
      expect(caffeine.metadata_timestamped_path(timestamp: :latest)).to eq(m_path)
    end

    it "generates and finds a metadata subdirectory for an installed Cask" do
      caffeine = Cask::CaskLoader.from_path(cask_path("local-caffeine"))

      described_class.new(caffeine).install

      subdir_name = "Casks"
      m_subdir = caffeine.metadata_subdir(subdir_name, timestamp: :now, create: true)
      expect(caffeine.metadata_subdir(subdir_name, timestamp: :latest)).to eq(m_subdir)
    end

    it "don't print cask installed message with --quiet option" do
      caffeine = Cask::CaskLoader.from_path(cask_path("local-caffeine"))
      expect do
        described_class.new(caffeine, quiet: true).install
      end.to output(nil).to_stdout
    end

    it "does NOT generate LATEST_DOWNLOAD_SHA256 file for installed Cask without version :latest" do
      caffeine = Cask::CaskLoader.from_path(cask_path("local-caffeine"))

      described_class.new(caffeine).install

      expect(caffeine.download_sha_path).not_to be_a_file
    end

    it "generates and finds LATEST_DOWNLOAD_SHA256 file for installed Cask with version :latest" do
      latest_cask = Cask::CaskLoader.from_path(cask_path("version-latest"))

      described_class.new(latest_cask).install

      expect(latest_cask.download_sha_path).to be_a_file
    end

    context "when loaded from the api with unsupported requirements" do
      let(:cask) { Cask::CaskLoader.from_path(cask_path("with-depends-on-macos-symbol")) }
      let(:download_queue) { instance_double(Homebrew::DownloadQueue, enqueue: nil) }
      let(:macos_requirement) { cask.depends_on.macos }

      before do
        allow(macos_requirement).to receive(:satisfied?).and_return(false)
        allow(macos_requirement).to receive(:message).with(type: :cask).and_return("macOS is required")
        allow(cask).to receive_messages(loaded_from_api?: true, supports_linux?: true)
      end

      it "checks requirements before enqueueing downloads" do
        expect do
          described_class.new(cask, download_queue:).enqueue_downloads
        end.to raise_error(Cask::CaskError, "with-depends-on-macos-symbol: macOS is required")
      end

      it "checks requirements before downloading during fetch" do
        expect do
          described_class.new(cask).fetch
        end.to raise_error(Cask::CaskError, "with-depends-on-macos-symbol: macOS is required")
      end
    end

    it "zap method only reports what it would do during a dry run", :aggregate_failures do
      caffeine = Cask::CaskLoader.from_path(cask_path("local-caffeine"))
      InstallHelper.stub_cask_installation(caffeine)

      expect { described_class.new(caffeine).zap(dry_run: true) }
        .to output(/\AWould \w+ Cask local-caffeine\n\z/).to_stdout
      expect(caffeine).to be_installed
    end

    it "zap method reinstall cask", :aggregate_failures do
      caffeine = Cask::CaskLoader.from_path(cask_path("local-caffeine"))
      described_class.new(caffeine).install

      expect(caffeine).to be_installed

      described_class.new(caffeine).zap

      expect(caffeine).not_to be_installed
      expect(Pathname(caffeine.config.appdir).join("Caffeine.app")).not_to be_a_symlink
    end

    it "zap method reports that it would zap during a dry run" do
      caffeine = Cask::CaskLoader.from_path(cask_path("local-caffeine"))

      expect { described_class.new(caffeine).zap(dry_run: true) }
        .to output("Would zap Cask local-caffeine\n").to_stdout
    end

    it "zap method runs zap directives alongside uninstall ones, removing files last" do
      cask = Cask::CaskLoader.from_path(cask_path("with-uninstall-and-zap"))
      dispatched = []
      allow_any_instance_of(Cask::Artifact::AbstractUninstall)
        .to receive(:dispatch_uninstall_directive) do |artifact, directive, **|
          dispatched << [artifact.class.dsl_key, directive] if artifact.directives[directive].present?
        end
      allow_any_instance_of(Cask::Artifact::UninstallPostflightSteps)
        .to receive(:uninstall_phase) { dispatched << [:uninstall_postflight] }

      described_class.new(cask, command: NeverSudoSystemCommand).zap

      expect(dispatched).to eq [
        [:uninstall, :quit], [:zap, :quit], [:zap, :script], [:uninstall, :delete],
        [:uninstall_postflight], [:zap, :pkgutil], [:zap, :delete], [:zap, :trash]
      ]
    end

    it "zap method tolerates an artifact target removed by an uninstall directive" do
      cask = Cask::CaskLoader.from_path(cask_path("with-uninstall-delete-app"))
      described_class.new(cask, command: NeverSudoSystemCommand).install

      expect { described_class.new(cask, command: NeverSudoSystemCommand).zap }.not_to raise_error
    end

    context "when an `rmdir:` directory holds an artifact" do
      after { FileUtils.rm_rf rmdir_directory }

      it "zap method removes directories emptied by removing artifacts" do
        cask = Cask::CaskLoader.from_path(cask_path("with-uninstall-rmdir-app"))
        described_class.new(cask).install

        described_class.new(cask).zap

        expect(rmdir_directory).not_to exist
      end
    end
  end

  describe "#backup" do
    it "does not raise when the staged version directory is already missing", :aggregate_failures do
      caffeine = Cask::CaskLoader.from_path(cask_path("local-caffeine"))
      installer = described_class.new(caffeine)
      installer.install

      FileUtils.rm_rf(caffeine.staged_path)
      FileUtils.rm_rf(caffeine.metadata_versioned_path)

      expect { installer.backup }.not_to raise_error
      expect(installer.backup_path).not_to exist
      expect(installer.backup_metadata_path).not_to exist
    end
  end

  describe "uninstall" do
    context "with an `uninstall rmdir:` directory holding an artifact" do
      after { FileUtils.rm_rf rmdir_directory }

      it "removes the directory once the artifact is removed" do
        cask = Cask::CaskLoader.from_path(cask_path("with-uninstall-rmdir-app"))
        described_class.new(cask).install

        described_class.new(cask).uninstall

        expect([rmdir_directory/"nested", rmdir_directory]).to match([not_to_exist, exist])
      end
    end

    context "with a complete uninstall" do
      let(:caffeine) { Cask::CaskLoader.from_path(cask_path("local-caffeine")) }

      before do
        installer = described_class.new(caffeine)

        installer.install
        installer.uninstall
      end

      it "fully uninstalls the cask", :aggregate_failures do
        expect(Cask::Caskroom.path.join("local-caffeine", caffeine.version, "Caffeine.app")).not_to be_a_directory
        expect(Cask::Caskroom.path.join("local-caffeine", caffeine.version)).not_to be_a_directory
        expect(Cask::Caskroom.path.join("local-caffeine")).not_to be_a_directory
      end
    end

    context "with Caskroom symlinks broken by uninstall" do
      let(:alias_link) { Cask::Caskroom.path.join("local-caffeine-renamed") }

      let(:unrelated_link) { Cask::Caskroom.path.join("alias-of-another-cask") }

      before do
        caffeine = Cask::CaskLoader.from_path(cask_path("local-caffeine"))
        alias_link
        unrelated_link
        installer = described_class.new(caffeine)
        installer.install
        FileUtils.ln_s "local-caffeine", alias_link
        FileUtils.ln_s "another-cask", unrelated_link

        installer.uninstall
      end

      it "removes the symlinks regardless of their names" do
        expect([alias_link.symlink?, unrelated_link.symlink?, Cask::Caskroom.path.join("local-caffeine").exist?])
          .to eq([false, true, false])
      end
    end

    context "with an installation moved to a different version directory" do
      let(:caffeine) { Cask::CaskLoader.from_path(cask_path("local-caffeine")) }

      let(:original) { Cask::Caskroom.path.join("local-caffeine", caffeine.version) }

      let(:moved) { Cask::Caskroom.path.join("local-caffeine", "#{caffeine.version}.1") }

      before { described_class.new(caffeine).install }

      it "moves the installed directory", :aggregate_failures do
        expect(original).to be_a_directory
        expect(moved).not_to be_a_directory
        FileUtils.mv(original, moved)
        expect(original).not_to be_a_directory
        expect(moved).to be_a_directory
      end

      it "uninstalls all versions if force is set", :aggregate_failures do
        FileUtils.mv(original, moved)
        described_class.new(caffeine, force: true).uninstall
        expect(original).not_to be_a_directory
        expect(moved).not_to be_a_directory
        expect(Cask::Caskroom.path.join("local-caffeine")).not_to be_a_directory
      end
    end
  end

  describe "uninstall_existing_cask" do
    it "uninstalls when cask file is outdated", :aggregate_failures do
      caffeine = Cask::CaskLoader.from_path(cask_path("local-caffeine"))
      described_class.new(caffeine).install

      expect(Cask::CaskLoader.from_path(cask_path("local-caffeine"))).to be_installed

      expect(caffeine).to receive(:installed?).once.and_return(true)
      outdate_caskfile = cask_path("invalid/invalid-depends-on-macos-bad-release")
      expect(caffeine).to receive(:installed_caskfile).once.and_return(outdate_caskfile)
      described_class.new(caffeine).uninstall_existing_cask

      expect(Cask::CaskLoader.from_path(cask_path("local-caffeine"))).not_to be_installed
    end
  end

  describe "#forbidden_tap_check" do
    subject(:homebrew_forbidden) { Tap.fetch("homebrew/forbidden") }

    before do
      allow(Tap).to receive_messages(allowed_taps: [allowed_third_party.name], forbidden_taps: forbidden_taps_set)
    end

    let(:allowed_third_party) { Tap.fetch("nothomebrew/allowed") }

    let(:disallowed_third_party) { Tap.fetch("nothomebrew/notallowed") }

    let(:forbidden_taps_set) { [homebrew_forbidden.name] }

    it "raises on forbidden tap on cask" do
      cask = Cask::Cask.new("homebrew-forbidden-tap", tap: homebrew_forbidden) do
        url "file://#{TEST_FIXTURE_DIR}/cask/container.tar.gz"
      end

      expect { described_class.new(cask).forbidden_tap_check }
        .to raise_error(Cask::CaskCannotBeInstalledError, /has the tap #{homebrew_forbidden}/)
    end

    it "raises on not allowed third-party tap on cask" do
      cask = Cask::Cask.new("homebrew-not-allowed-tap", tap: disallowed_third_party) do
        url "file://#{TEST_FIXTURE_DIR}/cask/container.tar.gz"
      end

      expect { described_class.new(cask).forbidden_tap_check }
        .to raise_error(Cask::CaskCannotBeInstalledError, /has the tap #{disallowed_third_party}/)
    end

    context "when the cask's tap is both not allowed and forbidden" do
      let(:forbidden_taps_set) { [disallowed_third_party.name] }

      it "explains both restrictions", :aggregate_failures do
        cask = Cask::Cask.new("homebrew-not-allowed-tap", tap: disallowed_third_party) do
          url "file://#{TEST_FIXTURE_DIR}/cask/container.tar.gz"
        end
        expected_message = <<~EOS.chomp
          Cask 'homebrew-not-allowed-tap' has been forbidden for installation because it has the tap #{disallowed_third_party}
          but this tap was not allowed by you in `$HOMEBREW_ALLOWED_TAPS` and
          was forbidden by you in `$HOMEBREW_FORBIDDEN_TAPS`.
        EOS

        expect { described_class.new(cask).forbidden_tap_check }
          .to raise_error(Cask::CaskCannotBeInstalledError) { |error| expect(error.to_s).to eq(expected_message) }
      end
    end

    it "does not raise on allowed tap on cask" do
      cask = Cask::Cask.new("third-party-allowed-tap", tap: allowed_third_party) do
        url "file://#{TEST_FIXTURE_DIR}/cask/container.tar.gz"
      end

      expect { described_class.new(cask).forbidden_tap_check }.not_to raise_error
    end

    it "says how to contact the owner of the restriction" do
      ENV["HOMEBREW_FORBIDDEN_OWNER_CONTACT"] = "Email it@example.com."
      cask = Cask::Cask.new("homebrew-forbidden-tap", tap: homebrew_forbidden) do
        url "file://#{TEST_FIXTURE_DIR}/cask/container.tar.gz"
      end

      expect { described_class.new(cask).forbidden_tap_check }.to raise_error(
        Cask::CaskCannotBeInstalledError, /in `\$HOMEBREW_FORBIDDEN_TAPS`\.\nEmail it@example\.com\.\z/
      )
    end

    context "with a dependency from a forbidden tap" do
      subject(:cask) do
        dependency = dep_name
        Cask::Cask.new("homebrew-forbidden-dependent-tap") do
          url "file://#{TEST_FIXTURE_DIR}/cask/container.tar.gz"
          depends_on formula: dependency
        end
      end

      let!(:dep_tap) { homebrew_forbidden }

      let(:dep_path) { dep_tap.new_formula_path(dep_name) }

      def dep_name = "homebrew-forbidden-dependency-tap"

      before do
        dep_path.parent.mkpath
        dep_path.write <<~RUBY
          class #{Formulary.class_s(dep_name)} < Formula
            url "foo"
            version "0.1"
          end
        RUBY
      end

      after { FileUtils.rm_r(dep_path.parent.parent) }

      it "raises an error" do
        expect { described_class.new(cask).forbidden_tap_check }
          .to raise_error(Cask::CaskCannotBeInstalledError, /from the #{dep_tap} tap but/)
      end

      it "explains the restriction", :aggregate_failures do
        expected_message = <<~EOS.chomp
          Cask 'homebrew-forbidden-dependent-tap' has been forbidden for installation because it has a dependency #{dep_tap}/#{dep_name}
          from the #{dep_tap} tap but this tap was forbidden by you in `$HOMEBREW_FORBIDDEN_TAPS`.
        EOS

        expect { described_class.new(cask).forbidden_tap_check }
          .to raise_error(Cask::CaskCannotBeInstalledError) { |error| expect(error.to_s).to eq(expected_message) }
      end
    end
  end

  describe "#forbidden_cask_and_formula_check" do
    it "still refuses all casks during deprecation" do
      ENV["HOMEBREW_FORBID_CASKS"] = "1"
      allow(Homebrew::EnvConfig).to receive(:odeprecated).with("HOMEBREW_FORBID_CASKS", nil, disable: false)
      cask = Cask::Cask.new("homebrew-forbidden-cask") do
        url "file://#{TEST_FIXTURE_DIR}/cask/container.tar.gz"
      end

      expect { described_class.new(cask).forbidden_cask_and_formula_check }
        .to raise_error(Cask::CaskCannotBeInstalledError, /HOMEBREW_FORBID_CASKS/)
    end

    it "raises on forbidden cask" do
      ENV["HOMEBREW_FORBIDDEN_CASKS"] = cask_name = "homebrew-forbidden-cask"
      cask = Cask::Cask.new(cask_name) do
        url "file://#{TEST_FIXTURE_DIR}/cask/container.tar.gz"
      end

      expect do
        described_class.new(cask).forbidden_cask_and_formula_check
      end.to raise_error(Cask::CaskCannotBeInstalledError, /forbidden for installation/)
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

      cask = Cask::Cask.new("homebrew-forbidden-dependent-cask") do
        url "file://#{TEST_FIXTURE_DIR}/cask/container.tar.gz"
        depends_on formula: dep_name
      end

      expect do
        described_class.new(cask).forbidden_cask_and_formula_check
      end.to raise_error(Cask::CaskCannotBeInstalledError, /#{dep_name} formula was forbidden/)
    end

    it "explains a forbidden dependency", :aggregate_failures do
      ENV["HOMEBREW_FORBIDDEN_FORMULAE"] = dep_name = "homebrew-forbidden-dependency-formula"
      CoreTap.instance.new_formula_path(dep_name).write <<~RUBY
        class #{Formulary.class_s(dep_name)} < Formula
          url "foo"
          version "0.1"
        end
      RUBY
      cask = Cask::Cask.new("homebrew-forbidden-dependent-cask") do
        url "file://#{TEST_FIXTURE_DIR}/cask/container.tar.gz"
        depends_on formula: dep_name
      end
      expected_message = <<~EOS
        Cask 'homebrew-forbidden-dependent-cask' has been forbidden for installation because it has a dependency #{dep_name} but the
        #{dep_name} formula was forbidden for installation by you in `HOMEBREW_FORBIDDEN_FORMULAE`.
      EOS

      expect { described_class.new(cask).forbidden_cask_and_formula_check }
        .to raise_error(Cask::CaskCannotBeInstalledError) { |error| expect(error.to_s).to eq(expected_message) }
    end

    it "says how to contact the owner of the restriction" do
      ENV["HOMEBREW_FORBIDDEN_CASKS"] = cask_name = "homebrew-forbidden-cask"
      ENV["HOMEBREW_FORBIDDEN_OWNER_CONTACT"] = "Email it@example.com."
      cask = Cask::Cask.new(cask_name) do
        url "file://#{TEST_FIXTURE_DIR}/cask/container.tar.gz"
      end

      expect { described_class.new(cask).forbidden_cask_and_formula_check }.to raise_error(
        Cask::CaskCannotBeInstalledError, /in `HOMEBREW_FORBIDDEN_CASKS`\.\nEmail it@example\.com\.\n\z/
      )
    end

    context "with dependencies from another tap" do
      let(:tap) { Tap.fetch("homebrew", "foo") }

      def dependent_cask(**dependency)
        Cask::Cask.new("homebrew-forbidden-dependent-cask") do
          url "file://#{TEST_FIXTURE_DIR}/cask/container.tar.gz"
          depends_on(**dependency)
        end
      end

      before do
        tap.cask_dir.mkpath
        (tap.cask_dir/"forbidden-dependency-cask.rb").write <<~RUBY
          cask "forbidden-dependency-cask" do
            version "1.0"
            url "file://#{TEST_FIXTURE_DIR}/cask/container.tar.gz"
          end
        RUBY
        formula_path = tap.new_formula_path("forbidden-dependency-formula")
        formula_path.dirname.mkpath
        formula_path.write <<~RUBY
          class ForbiddenDependencyFormula < Formula
            url "foo"
            version "0.1"
          end
        RUBY
      end

      test_each(["forbidden-dependency-cask", "homebrew/foo/forbidden-dependency-cask"]) do |forbidden|
        it "raises on a cask dependency when #{forbidden} is forbidden" do
          ENV["HOMEBREW_FORBIDDEN_CASKS"] = forbidden
          installer = described_class.new(dependent_cask(cask: "#{tap}/forbidden-dependency-cask"))

          expect { installer.forbidden_cask_and_formula_check }.to raise_error(
            Cask::CaskCannotBeInstalledError,
            /has a dependency #{forbidden} but the\n#{forbidden} cask was forbidden .* in `HOMEBREW_FORBIDDEN_CASKS`/,
          )
        end
      end

      it "allows a cask dependency when only other casks are forbidden" do
        ENV["HOMEBREW_FORBIDDEN_CASKS"] = "another-cask"
        installer = described_class.new(dependent_cask(cask: "#{tap}/forbidden-dependency-cask"))

        expect { installer.forbidden_cask_and_formula_check }.not_to raise_error
      end

      it "raises on a formula dependency forbidden by its full name" do
        ENV["HOMEBREW_FORBIDDEN_FORMULAE"] = dep_name = "#{tap}/forbidden-dependency-formula"
        installer = described_class.new(dependent_cask(formula: dep_name))

        expect { installer.forbidden_cask_and_formula_check }.to raise_error(
          Cask::CaskCannotBeInstalledError,
          /#{dep_name} formula was forbidden .* in `HOMEBREW_FORBIDDEN_FORMULAE`/,
        )
      end
    end
  end

  describe "#forbidden_cask_artifacts_check" do
    before do
      allow(Homebrew::EnvConfig).to receive(:odeprecated).with("HOMEBREW_FORBIDDEN_CASK_ARTIFACTS", nil,
                                                               disable: false)
    end

    it "raises when cask contains forbidden pkg artifact" do
      ENV["HOMEBREW_FORBIDDEN_CASK_ARTIFACTS"] = "pkg"
      cask = Cask::Cask.new("homebrew-pkg-cask") do
        url "file://#{TEST_FIXTURE_DIR}/cask/container.tar.gz"
        pkg "MyInstaller.pkg"
      end

      expect do
        described_class.new(cask).forbidden_cask_artifacts_check
      end.to raise_error(Cask::CaskCannotBeInstalledError, /contains a 'pkg' artifact/)
    end

    it "explains a forbidden artifact", :aggregate_failures do
      ENV["HOMEBREW_FORBIDDEN_CASK_ARTIFACTS"] = "pkg"
      cask = Cask::Cask.new("homebrew-pkg-cask") do
        url "file://#{TEST_FIXTURE_DIR}/cask/container.tar.gz"
        pkg "MyInstaller.pkg"
      end
      expected_message = <<~EOS
        Cask 'homebrew-pkg-cask' has been forbidden for installation because it contains a 'pkg' artifact, which is forbidden for installation by you in `HOMEBREW_FORBIDDEN_CASK_ARTIFACTS`.
      EOS

      expect { described_class.new(cask).forbidden_cask_artifacts_check }
        .to raise_error(Cask::CaskCannotBeInstalledError) { |error| expect(error.to_s).to eq(expected_message) }
    end

    it "raises when cask contains forbidden installer artifact" do
      ENV["HOMEBREW_FORBIDDEN_CASK_ARTIFACTS"] = "installer"
      cask = Cask::Cask.new("homebrew-installer-cask") do
        url "file://#{TEST_FIXTURE_DIR}/cask/container.tar.gz"
        installer script: {
          executable: "MyInstaller.sh",
          args:       ["--silent"],
        }
      end

      expect do
        described_class.new(cask).forbidden_cask_artifacts_check
      end.to raise_error(Cask::CaskCannotBeInstalledError, /contains a 'installer' artifact/)
    end

    it "raises when cask contains multiple forbidden artifacts" do
      ENV["HOMEBREW_FORBIDDEN_CASK_ARTIFACTS"] = "pkg installer"
      cask = Cask::Cask.new("homebrew-multi-forbidden-cask") do
        url "file://#{TEST_FIXTURE_DIR}/cask/container.tar.gz"
        pkg "MyInstaller.pkg"
      end

      expect do
        described_class.new(cask).forbidden_cask_artifacts_check
      end.to raise_error(Cask::CaskCannotBeInstalledError, /contains a 'pkg' artifact/)
    end

    it "does not raise when cask does not contain forbidden artifacts" do
      ENV["HOMEBREW_FORBIDDEN_CASK_ARTIFACTS"] = "pkg installer"
      cask = Cask::Cask.new("homebrew-allowed-cask") do
        url "file://#{TEST_FIXTURE_DIR}/cask/container.tar.gz"
        app "MyApp.app"
      end

      expect { described_class.new(cask).forbidden_cask_artifacts_check }.not_to raise_error
    end

    it "says how to contact the owner of the restriction" do
      ENV["HOMEBREW_FORBIDDEN_CASK_ARTIFACTS"] = "pkg"
      ENV["HOMEBREW_FORBIDDEN_OWNER_CONTACT"] = "Email it@example.com."
      cask = Cask::Cask.new("homebrew-pkg-cask") do
        url "file://#{TEST_FIXTURE_DIR}/cask/container.tar.gz"
        pkg "MyInstaller.pkg"
      end

      expect { described_class.new(cask).forbidden_cask_artifacts_check }.to raise_error(
        Cask::CaskCannotBeInstalledError, /in `HOMEBREW_FORBIDDEN_CASK_ARTIFACTS`\.\nEmail it@example\.com\.\n\z/
      )
    end
  end

  describe "#prelude" do
    it "raises on forbidden cask before downloading", :aggregate_failures do
      ENV["HOMEBREW_FORBIDDEN_CASKS"] = cask_name = "homebrew-forbidden-cask"
      cask = Cask::Cask.new(cask_name) do
        url "file://#{TEST_FIXTURE_DIR}/cask/container.tar.gz"
        app "Fake.app"
      end
      installer = described_class.new(cask)

      expect(installer).not_to receive(:download)

      expect { installer.prelude }.to raise_error(Cask::CaskCannotBeInstalledError, /forbidden for installation/)
    end

    it "does not download the cask to check its dependencies" do
      ENV["HOMEBREW_FORBIDDEN_FORMULAE"] = "homebrew-forbidden-formula"
      cask = Cask::Cask.new("homebrew-allowed-cask") do
        url "file://#{TEST_FIXTURE_DIR}/cask/container.tar.gz"
        app "Fake.app"
      end
      installer = described_class.new(cask)

      expect(installer).not_to receive(:download)

      installer.prelude
    end
  end

  describe "#fetch" do
    let(:dep_name) { "homebrew-forbidden-dependency-formula" }
    let(:cask) do
      dep_name = self.dep_name
      Cask::Cask.new("homebrew-forbidden-dependent-cask") do
        url "file://#{TEST_FIXTURE_DIR}/cask/container.tar.gz"
        depends_on formula: dep_name
      end
    end

    before do
      ENV["HOMEBREW_FORBIDDEN_FORMULAE"] = dep_name
      CoreTap.instance.new_formula_path(dep_name).write <<~RUBY
        class #{Formulary.class_s(dep_name)} < Formula
          url "foo"
          version "0.1"
        end
      RUBY
    end

    it "raises on forbidden dependency after downloading" do
      expect { described_class.new(cask).fetch }
        .to raise_error(Cask::CaskCannotBeInstalledError, /#{dep_name} formula was forbidden/)
    end

    it "raises on forbidden dependency when installed as a dependency" do
      expect { described_class.new(cask, top_level: false).fetch }
        .to raise_error(Cask::CaskCannotBeInstalledError, /#{dep_name} formula was forbidden/)
    end
  end

  describe "#enqueue_downloads" do
    context "with an API-loaded cask" do
      let!(:cask) do
        Cask::Cask.new("api-cask", loaded_from_api: true, loaded_from_internal_api: true) do
          url "https://example.com/source-cask.zip"
          version "0.9"
          sha256 "d7b9f4e8bf83608b71fe958a99f19f2e5e68bb2582965d32e41759c24f1aef97"
          app "Fake.app"
        end
      end

      let!(:cask_struct) do
        Homebrew::API::CaskStruct.new(
          sha256:   "d7b9f4e8bf83608b71fe958a99f19f2e5e68bb2582965d32e41759c24f1aef97",
          url_args: ["https://example.com/api-cask.zip"],
          version:  "1.0",
        )
      end

      let(:download_queue) { instance_double(Homebrew::DownloadQueue) }

      let(:installer) { described_class.new(cask, download_queue:) }

      before { allow(Homebrew::API::Internal).to receive(:cask_struct).with("api-cask").and_return(cask_struct) }

      it "uses API metadata for downloads", :aggregate_failures do
        expect(download_queue).to receive(:enqueue) do |download|
          expect(download).to be_a(Cask::Download)
          expect(download.url.to_s).to eq("https://example.com/api-cask.zip")
        end
        installer.enqueue_downloads
      end
    end

    context "with localised downloads in the API" do
      let(:source_cask) { Cask::CaskLoader.load("with-languages") }

      let(:cask_struct) do
        Homebrew::API::Cask::CaskStructGenerator.generate_cask_struct_hash(
          source_cask.to_hash_with_variations,
        )
      end

      let(:cask) do
        config = Cask::Config.new(explicit: { languages: ["zh"] })
        Cask::CaskLoader::FromAPILoader.new(
          "language-api-cask",
          from_json:          cask_struct.serialize,
          from_internal_json: true,
        ).load(config:)
      end

      let(:download_queue) { instance_double(Homebrew::DownloadQueue) }

      let(:installer) { described_class.new(cask, download_queue:) }

      before do
        allow(cask).to receive(:supports_linux?).and_return(true)
        allow(cask.depends_on.macos).to receive(:satisfied?).and_return(true)
        allow(Homebrew::API::Internal).to receive(:cask_struct).with("language-api-cask").and_return(cask_struct)
      end

      it "enqueues the selected language download from API data", :aggregate_failures do
        expect(download_queue).to receive(:enqueue) do |download|
          expect(download.url.to_s).to eq("file://#{TEST_FIXTURE_DIR}/cask/container.tar.gz")
        end

        installer.enqueue_downloads
      end
    end

    def fetch_downloads(installer, download_queue)
      installer.enqueue_downloads
      download_queue.fetch
    ensure
      download_queue.shutdown
    end

    shared_context "with a pre-staged download" do
      let(:cask) { Cask::CaskLoader.from_path(cask_path("local-caffeine")) }

      let(:download_queue) { Homebrew::DownloadQueue.new(pour: true) }

      let(:installer) { described_class.new(cask, download_queue:, defer_fetch: true) }

      let(:queued_staged_path) { installer.downloader.staged_path_from_download_queue }

      let(:queued_staged_marker) { installer.downloader.staged_path_from_download_queue_marker }
    end

    context "with a pre-staged download" do
      include_context "with a pre-staged download"

      before do
        queued_staged_path
        queued_staged_marker
        fetch_downloads(installer, download_queue)
      end

      it "stages the download outside Caskroom before install", :aggregate_failures do
        expect(cask.staged_path).not_to exist
        expect(cask).not_to be_installed
        expect(queued_staged_path/"Caffeine.app").to be_a_directory
        expect(queued_staged_marker).to exist
      end

      it "installs the staged app without extracting it again", :aggregate_failures do
        expect(installer).not_to receive(:extract_primary_container)

        installer.stage

        expect(cask.staged_path/"Caffeine.app").to be_a_directory
        expect(cask).to be_installed
      end
    end

    context "with a pre-staged download when a dependency fails before staging" do
      include_context "with a pre-staged download"

      before do
        queued_staged_path
        queued_staged_marker
        fetch_downloads(installer, download_queue)

        allow(installer).to receive(:satisfy_cask_and_formula_dependencies)
          .and_raise(Cask::CaskError, "dependency failed")
      end

      it "removes the pre-staged download", :aggregate_failures do
        expect(installer.downloader.staged_path_from_download_queue_marker).to exist
        expect { installer.install }.to raise_error(Cask::CaskError, "dependency failed")
        expect(installer.downloader.staged_path_from_download_queue).not_to exist
        expect(installer.downloader.staged_path_from_download_queue_marker).not_to exist
      end

      it "removes the download even if restoring the backup fails", :aggregate_failures do
        expect(installer.downloader.staged_path_from_download_queue_marker).to exist
        allow(installer).to receive(:restore_backup).and_raise("restore failed")

        expect { installer.install }.to raise_error(RuntimeError, "restore failed")
        expect(installer.downloader.staged_path_from_download_queue).not_to exist
        expect(installer.downloader.staged_path_from_download_queue_marker).not_to exist
      end
    end

    context "if removing the pre-staged download fails" do
      let(:installer) do
        cask = Cask::CaskLoader.from_path(cask_path("local-caffeine"))
        described_class.new(cask, defer_fetch: true)
      end

      it "reports the original install error" do
        allow(installer).to receive(:satisfy_cask_and_formula_dependencies)
          .and_raise(Cask::CaskError, "dependency failed")
        allow(installer.downloader).to receive(:purge_staged_from_download_queue).and_raise("purge failed")

        expect { installer.install }
          .to raise_error(Cask::CaskError, "dependency failed").and output(/purge failed/).to_stderr
      end
    end

    context "with an archive containing a nested Zip file" do
      let(:download) { mktmpdir/"api-nested-cask.tar.gz" }

      let(:cask) do
        archive = download
        Cask::Cask.new("api-nested-cask", loaded_from_api: true, loaded_from_internal_api: true) do
          version "1.2.3"
          sha256 archive.sha256
          url "file://#{archive}"
          container nested: "NestedApp.zip"
          app "Caffeine.app"
        end
      end

      before do
        container_dir = mktmpdir
        FileUtils.cp(TEST_FIXTURE_DIR/"cask/caffeine.zip", container_dir/"NestedApp.zip")
        (container_dir/"README").write("NestedApp.zip contains the application")
        system "tar", "--create", "--gzip", "--file", download.to_s, "--directory", container_dir.to_s, "."

        cask

        cask_struct = Homebrew::API::CaskStruct.from_hash({
          "container_args"    => { nested: "NestedApp.zip", type: nil },
          "container_present" => true,
          "sha256"            => download.sha256,
          "url_args"          => ["file://#{download}"],
          "version"           => "1.2.3",
        })
        allow(Homebrew::API::Internal).to receive(:cask_struct).with("api-nested-cask").and_return(cask_struct)
      end

      it "stages nested containers for API-loaded casks" do
        download_queue = Homebrew::DownloadQueue.new(pour: true)
        installer = described_class.new(cask, download_queue:, defer_fetch: true)

        fetch_downloads(installer, download_queue)
        installer.stage

        expect(cask.staged_path/"Caffeine.app").to be_a_directory
      end
    end

    context "with missing unpack dependencies" do
      let(:cask) { Cask::CaskLoader.from_path(cask_path("container-bzip2")) }

      let(:download_queue) { Homebrew::DownloadQueue.new(pour: true) }

      let(:installer) { described_class.new(cask, download_queue:, defer_fetch: true) }

      let!(:queued_staged_path) { installer.downloader.staged_path_from_download_queue }

      let!(:queued_staged_marker) { installer.downloader.staged_path_from_download_queue_marker }

      before { allow_any_instance_of(Formula).to receive(:any_version_installed?).and_return(false) }

      it "does not stage queued downloads", :aggregate_failures do
        expect(installer).not_to receive(:extract_primary_container)
        fetch_downloads(installer, download_queue)
        expect([cask.staged_path, queued_staged_path, queued_staged_marker]).to all(satisfy { |path| !path.exist? })
        expect(cask).not_to be_installed
      end
    end
  end

  describe "#enqueue_dependency_downloads" do
    let(:caffeine) { Cask::CaskLoader.from_path(cask_path("local-caffeine")) }
    let(:installer) { described_class.new(caffeine) }

    it "skips dependency resolution when the cask download failed" do
      cask = Cask::CaskLoader.from_path(cask_path("local-caffeine"))
      installer = described_class.new(cask, download_queue: instance_double(Homebrew::DownloadQueue))
      installer.download_failed!

      expect(installer).not_to receive(:cask_and_formula_dependencies)

      installer.enqueue_dependency_downloads
    end

    def stub_missing_dependency(installer)
      dependency = formula("cask-dependency", url: "https://brew.sh/cask-dependency-1.0.tar.gz")
      allow(installer).to receive_messages(cask_and_formula_dependencies:         [dependency],
                                           missing_cask_and_formula_dependencies: [dependency])
      allow(dependency).to receive_messages(any_version_installed?: false, optlinked?: false)
    end

    context "with a missing formula dependency" do
      let(:queue) { instance_double(Homebrew::DownloadQueue, failed_downloads: []) }

      let(:installer) { described_class.new(caffeine, download_queue: queue) }

      before { stub_missing_dependency(installer) }

      it "enqueues formula dependencies in the supplied queue" do
        expect(Homebrew::Install).to receive(:enqueue_formulae).with(anything, download_queue: equal(queue))
        installer.enqueue_dependency_downloads
      end
    end

    context "with a missing formula dependency and enqueued formula dependencies" do
      let(:queue) { instance_double(Homebrew::DownloadQueue, failed_downloads: []) }

      let(:installer) { described_class.new(caffeine, download_queue: queue) }

      let(:formula_installers) { [] }

      before do
        stub_missing_dependency(installer)

        allow(Homebrew::Install).to receive(:enqueue_formulae) { |installers, **| formula_installers.concat(installers) }
        installer.enqueue_dependency_downloads
        formula_installers.each { |dependency| allow(dependency).to receive_messages(install: nil, finish: nil) }
        allow(Homebrew::Install).to receive(:perform_preinstall_checks_once)
      end

      it "reuses formula dependencies fetched before installation", :aggregate_failures do
        expect(Homebrew::Install).not_to receive(:fetch_formulae)
        expect(Homebrew::Install).to receive(:reject_failed_downloads).with(formula_installers,
                                                                            download_queue: queue)
                                                                      .and_return(formula_installers)

        installer.satisfy_cask_and_formula_dependencies
      end
    end

    context "with cask dependencies" do
      let(:calls) { [] }

      before do
        dependency_installers = ["b", "c"].map do |token|
          dependency = Cask::Cask.new(token)
          allow(dependency).to receive(:installed?).and_return(false)
          dependency_installer = instance_double(described_class, cask: dependency, download_failed?: false,
                                                 prelude: nil)
          allow(dependency_installer).to receive(:download_with_checks) { calls << :"download_#{token}" }
          allow(dependency_installer).to receive(:check_conflicts) { calls << :"check_#{token}" }
          allow(dependency_installer).to receive(:install) { calls << :"install_#{token}" }
          dependency_installer
        end
        dependencies = dependency_installers.map(&:cask)
        allow(installer).to receive_messages(cask_and_formula_dependencies:         dependencies,
                                             missing_cask_and_formula_dependencies: dependencies,
                                             dependency_installers:                 [dependency_installers, []])
        allow(Utils::Analytics).to receive(:report_installs).with(casks: dependency_installers) { calls << :report }
      end

      it "downloads and reports each dependency and checks conflicts just before installation" do
        installer.satisfy_cask_and_formula_dependencies

        expect(calls).to eq([:download_b, :download_c, :report, :check_b, :install_b, :check_c, :install_c])
      end
    end
  end

  describe "#stage" do
    it "purges the versioned files when the download cannot be staged", :aggregate_failures do
      cask = Cask::CaskLoader.from_path(cask_path("bad-checksum"))

      expect { described_class.new(cask).stage }
        .to raise_error(ChecksumMismatchError)
        .and output(/Purging files for version 1\.2\.3 of Cask bad-checksum/).to_stdout
      expect(cask.staged_path).not_to exist
    end
  end

  describe "#satisfy_cask_and_formula_dependencies" do
    let(:cask) { Cask::CaskLoader.from_path(cask_path("with-depends-on-cask")) }
    let(:dependency) { Cask::CaskLoader.load("local-transmission-zip") }

    it "reports when every dependency is already installed" do
      InstallHelper.stub_cask_installation(dependency)

      expect { described_class.new(cask).satisfy_cask_and_formula_dependencies }
        .to output(/^All dependencies satisfied\.$/).to_stdout
    end

    it "warns and installs nothing when cask dependencies are skipped", :aggregate_failures do
      expect { described_class.new(cask, skip_cask_deps: true).satisfy_cask_and_formula_dependencies }
        .to output(/`--skip-cask-deps` is set; skipping installation of local-transmission-zip\./).to_stderr
        .and output(/Installing dependencies: local-transmission-zip/).to_stdout
      expect(dependency).not_to be_installed
    end

    it "fails when a dependency could not be downloaded" do
      installer = described_class.new(cask)
      installer.dependency_installers.first.each(&:download_failed!)

      expect { installer.satisfy_cask_and_formula_dependencies }
        .to raise_error(Cask::CaskError, "Dependency download failed for local-transmission-zip.")
        .and output(/Installing dependencies: local-transmission-zip/).to_stdout
    end
  end

  describe "#load_installed_caskfile!" do
    context "with an untrusted Cask installed from a Ruby caskfile" do
      let(:cask) { Cask::CaskLoader.load("with-alt-target") }

      before do
        InstallHelper.stub_cask_installation(cask)
        tab = cask.tab
        tab.uninstall_artifacts = [{ "app" => ["Caffeine.app", { "target" => "Recorded.app" }] }]
        tab.write
        cask.installed_caskfile&.sub_ext(".rb")&.write('raise "untrusted installed cask evaluated"')
        cask.installed_caskfile&.sub_ext(".json")&.unlink
        allow(Homebrew::EnvConfig).to receive(:require_tap_trust?).and_return(true)
        allow(Homebrew::Trust).to receive(:trusted?).and_return(false)
      end

      it "rebuilds the recorded artifacts with their options", :aggregate_failures do
        installer = described_class.new(cask)

        expect { installer.load_installed_caskfile! }.to output(/Skipping loading untrusted Cask/).to_stderr
        expect(installer.artifacts.grep(Cask::Artifact::App).map(&:target))
          .to eq([cask.config.appdir/"Recorded.app"])
      end
    end

    it "recovers the installed version when the installed caskfile contains invalid JSON" do
      InstallHelper.stub_cask_installation(Cask::CaskLoader.from_path(cask_path("outdated/local-caffeine")))
      installer = described_class.new(Cask::CaskLoader.from_path(cask_path("local-caffeine")))
      installer.cask.installed_caskfile&.write("not json")

      installer.load_installed_caskfile!

      expect(installer.cask.version).to eq("1.2.2")
    end

    context "with recoverable metadata and a broken installed caskfile" do
      let(:cask) { Cask::CaskLoader.from_path(cask_path("local-caffeine")) }

      let(:recovered_cask) do
        Cask::Cask.new(cask.token) do
          version "1.0"
          app "Recovered.app"
        end
      end

      let(:installed_caskfile) { mktmpdir/"local-caffeine.json" }

      let(:recover_from_installed_caskfile_call) do
        receive(:recover_from_installed_caskfile)
          .with(installed_caskfile, tab: an_instance_of(Cask::Tab), fallback_cask: cask)
          .and_return(recovered_cask)
      end

      before do
        installed_caskfile.write("{}")
        allow(Cask::Migrator).to receive(:migrate_if_needed)
        allow(cask).to receive(:installed_caskfile).and_return(installed_caskfile)
        allow(Cask::CaskLoader).to receive(:load_from_installed_caskfile)
          .with(installed_caskfile)
          .and_raise(Cask::CaskInvalidError.new(cask.token, "broken DSL"))
      end

      it "uses recovered installed metadata before falling back to the current cask", :aggregate_failures do
        expect(Cask::CaskLoader).to recover_from_installed_caskfile_call

        installer = described_class.new(cask)
        installer.load_installed_caskfile!

        expect(installer.cask).to equal(recovered_cask)
      end
    end
  end

  describe "rename operations" do
    let(:tmpdir) { mktmpdir }
    let(:staged_path) { Pathname(tmpdir) }

    after do
      FileUtils.rm_rf(tmpdir) if tmpdir && File.exist?(tmpdir)
    end

    context "with a rename operation" do
      before do
        # Create test files
        (staged_path / "Original App.app").mkpath
        (staged_path / "Original App.app" / "Contents").mkpath

        cask = Cask::Cask.new("rename-test-cask") do
          url "file://#{TEST_FIXTURE_DIR}/cask/caffeine.zip"
          rename "Original App.app", "Renamed App.app"
          app "Renamed App.app"
        end

        # Mock the staged_path to point to our test directory
        allow(cask).to receive(:staged_path).and_return(staged_path)

        installer = described_class.new(cask)
        installer.process_rename_operations
      end

      it "processes the rename after extraction" do
        expect([staged_path / "Renamed App.app", staged_path / "Original App.app"])
          .to match([be_a_directory, not_to_exist])
      end
    end

    context "with multiple rename operations" do
      before do
        # Create test file
        (staged_path / "Original.app").mkpath

        cask = Cask::Cask.new("multi-rename-test-cask") do
          url "file://#{TEST_FIXTURE_DIR}/cask/caffeine.zip"
          rename "Original.app", "First Rename.app"
          rename "First Rename.app", "Final Name.app"
          app "Final Name.app"
        end

        allow(cask).to receive(:staged_path).and_return(staged_path)

        installer = described_class.new(cask)
        installer.process_rename_operations
      end

      it "processes renames in order", :aggregate_failures do
        expect(staged_path / "Final Name.app").to be_a_directory
        expect(staged_path / "Original.app").not_to exist
        expect(staged_path / "First Rename.app").not_to exist
      end
    end

    context "with glob patterns" do
      before do
        # Create test file with version
        (staged_path / "Test App v1.2.3.pkg").write("test content")

        cask = Cask::Cask.new("glob-rename-test-cask") do
          url "file://#{TEST_FIXTURE_DIR}/cask/caffeine.zip"
          rename "Test App*.pkg", "Test App.pkg"
          pkg "Test App.pkg"
        end

        allow(cask).to receive(:staged_path).and_return(staged_path)

        installer = described_class.new(cask)
        installer.process_rename_operations
      end

      it "expands the patterns in rename operations", :aggregate_failures do
        expect(staged_path / "Test App.pkg").to be_a_file
        expect((staged_path / "Test App.pkg").read).to eq("test content")
        expect(staged_path / "Test App v1.2.3.pkg").not_to exist
      end
    end

    context "when no files match rename pattern" do
      let(:cask) do
        Cask::Cask.new("no-match-rename-test-cask") do
          url "file://#{TEST_FIXTURE_DIR}/cask/caffeine.zip"
          rename "NonExistent*.app", "Target.app"
          app "Different.app"
        end
      end

      before do
        # Create a different file
        (staged_path / "Different.app").mkpath

        allow(cask).to receive(:staged_path).and_return(staged_path)
      end

      it "does nothing", :aggregate_failures do
        installer = described_class.new(cask)

        expect { installer.process_rename_operations }.not_to raise_error
        expect(staged_path / "Different.app").to be_a_directory
        expect(staged_path / "Target.app").not_to exist
      end
    end
  end
end
