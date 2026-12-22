# typed: strict
# frozen_string_literal: true

require "cask/installer"
require "cask/reinstall"

RSpec.describe Cask::Reinstall, :cask do
  sig { returns(Cask::Cask) }
  let(:cask) { Cask::CaskLoader.from_path(cask_path("local-caffeine")) }

  it "displays the reinstallation progress" do
    caffeine = Cask::CaskLoader.from_path(cask_path("local-caffeine"))

    Cask::Installer.new(caffeine).install

    output = Regexp.new <<~EOS
      ==> Uninstalling Cask local-caffeine
      ==> Backing up App 'Caffeine.app' to '.*Caffeine.app'
      ==> Removing App '.*Caffeine.app'
      ==> Purging files for version 1.2.3 of Cask local-caffeine
      ==> Installing Cask local-caffeine
      ==> Moving App 'Caffeine.app' to '.*Caffeine.app'
      .*local-caffeine was successfully installed\\.
    EOS

    expect { described_class.reinstall_casks(Cask::CaskLoader.load("local-caffeine")) }
      .to output(output).to_stdout.and output(/==> Fetching downloads for: local-caffeine/).to_stderr
  end

  it "displays the reinstallation progress with zapping" do
    caffeine = Cask::CaskLoader.from_path(cask_path("local-caffeine"))

    Cask::Installer.new(caffeine).install

    output = Regexp.new <<~EOS
      ==> Zapping Cask local-caffeine
      ==> Backing up App 'Caffeine.app' to '.*Caffeine.app'
      ==> Removing App '.*Caffeine.app'
      ==> Trashing files:
      .*org.example.caffeine.plist
      ==> Removing all staged versions of Cask 'local-caffeine'
      ==> Installing Cask local-caffeine
      ==> Moving App 'Caffeine.app' to '.*Caffeine.app'
      .*local-caffeine was successfully installed\\.
    EOS

    expect { described_class.reinstall_casks(Cask::CaskLoader.load("local-caffeine"), zap: true) }
      .to output(output).to_stdout.and output(/==> Fetching downloads for: local-caffeine/).to_stderr
  end

  it "allows reinstalling a Cask", :aggregate_failures do
    Cask::Installer.new(Cask::CaskLoader.from_path(cask_path("local-transmission-zip"))).install

    expect(Cask::CaskLoader.from_path(cask_path("local-transmission-zip"))).to be_installed

    described_class.reinstall_casks(Cask::CaskLoader.load("local-transmission-zip"))
    expect(Cask::CaskLoader.from_path(cask_path("local-transmission-zip"))).to be_installed
  end

  describe ".reinstall_casks" do
    sig { returns(String) }
    let!(:app) do
      caffeine = Cask::CaskLoader.from_path(cask_path("local-caffeine"))
      Cask::Installer.new(caffeine).install
      (caffeine.config.appdir/"Caffeine.app").to_s
    end

    it "preserves Finder tags on reinstalled apps", :needs_macos do
      red_work_tag = "Work\n6"
      MacOS::FFI.set_xattr(app, MacOS::FFI::FINDER_TAGS_XATTR, red_work_tag)

      described_class.reinstall_casks(Cask::CaskLoader.load("local-caffeine"))

      expect(MacOS::FFI.get_xattr(app, MacOS::FFI::FINDER_TAGS_XATTR)).to eq(red_work_tag)
    end
  end

  context "when adopting an app that the previous cask did not own" do
    sig { params(fail_install: T::Boolean).returns([Cask::Cask, Pathname]) }
    def cask_with_existing_app(fail_install: false)
      cask = Cask::CaskLoader.from_path(cask_path("local-caffeine"))
      Cask::Installer.new(cask).install
      target_path = cask.config.appdir/"Other Caffeine.app"
      FileUtils.cp_r cask.config.appdir/"Caffeine.app", target_path
      app = 'app "Caffeine.app", target: "Other Caffeine.app"'
      app = "binary \"missing-binary\"\n  #{app}" if fail_install
      replacement_cask = Cask::CaskLoader.from_content(cask_path("local-caffeine").read.sub('app "Caffeine.app"',
                                                                                            app))

      [replacement_cask, target_path]
    end

    sig { returns(Homebrew::DownloadQueue) }
    subject(:download_queue) { Homebrew::DownloadQueue.default }

    sig { returns([Cask::Cask, Pathname]) }
    let(:failed_install) { cask_with_existing_app(fail_install: true) }

    it "preserves the existing app when reinstalling successfully" do
      replacement_cask, target_path = cask_with_existing_app
      original_inode = target_path.stat.ino

      expect([described_class.reinstall_casks(replacement_cask, adopt: true), target_path.stat.ino])
        .to eq([[replacement_cask], original_inode])
    end

    sig { params(failing_cask: Cask::Cask, supplied_installers: T::Boolean).void }
    def expect_failed_install(failing_cask, supplied_installers:)
      if supplied_installers
        cask_installers = [Cask::Installer.new(failing_cask, adopt: true, reinstall: true,
                                                          download_queue:, defer_fetch: true)]
      end
      expect do
        described_class.reinstall_casks(failing_cask, adopt: true, binaries: true,
                                                     download_queue:, cask_installers:)
      end.to output(/missing-binary.*not there/).to_stderr
    end

    test_each([false, true]) do |supplied_installers|
      context "with supplied installers set to #{supplied_installers}" do
        it "rolls back a failed reinstall over an existing app" do
          failing_cask, target_path = failed_install
          original_inode = target_path.stat.ino
          expect_failed_install(failing_cask, supplied_installers:)
          expect(target_path.stat.ino).to eq(original_inode)
        end

        it "removes a new app after a failed reinstall" do
          failing_cask, target_path = failed_install
          FileUtils.rm_r target_path
          expect_failed_install(failing_cask, supplied_installers:)
          expect(target_path).not_to exist
        end
      end
    end
  end

  context "when one raises" do
    sig { returns(Cask::Installer) }
    subject(:successful_installer) { instance_double(Cask::Installer, cask: casks.last) }

    sig { returns([Cask::Cask, Cask::Cask]) }
    let(:casks) do
      [
        Cask::CaskLoader.from_path(cask_path("local-caffeine")),
        Cask::CaskLoader.from_path(cask_path("local-transmission-zip")),
      ]
    end

    before do
      casks.each { |cask| Cask::Installer.new(cask).install }

      failing_installer = instance_double(Cask::Installer, cask: casks.first)
      allow(failing_installer).to receive_messages(prelude: nil, enqueue_downloads: nil,
                                                   enqueue_dependency_downloads: nil)
      allow(failing_installer).to receive(:install).and_raise(Cask::CaskError.new("reinstall failed"))

      allow(successful_installer).to receive_messages(prelude: nil, enqueue_downloads: nil,
                                                      enqueue_dependency_downloads: nil)

      allow(Cask::Installer).to receive(:new).and_return(failing_installer, successful_installer)
    end

    it "continues reinstalling remaining casks", :aggregate_failures do
      expect(successful_installer).to receive(:install)
      expect { described_class.reinstall_casks(*casks) }.to output(/local-caffeine: reinstall failed/).to_stderr
    end
  end

  it "skips all casks when none of the supplied installers survived prefetch" do
    cask = Cask::CaskLoader.from_path(cask_path("local-caffeine"))

    expect(described_class.reinstall_casks(cask, skip_prefetch: true, cask_installers: [])).to be_empty
  end

  it "returns reinstalled casks without a caveat mode option", :aggregate_failures do
    installer = instance_double(Cask::Installer, cask:, install: nil)
    expect(Cask::Installer).to receive(:new).with(cask, hash_not_including(:defer_caveats)).and_return(installer)
    expect(described_class.reinstall_casks(cask, skip_prefetch: true)).to eq([cask])
  end

  context "with supplied installers" do
    sig { returns(Cask::Cask) }
    let!(:requested_cask) { Cask::CaskLoader.from_path(cask_path("local-caffeine")) }

    it "returns their casks" do
      reinstalled_cask = Cask::CaskLoader.from_path(cask_path("local-transmission-zip"))
      installer = Cask::Installer.allocate
      allow(installer).to receive_messages(cask: reinstalled_cask, install: nil)

      expect(described_class.reinstall_casks(requested_cask, skip_prefetch: true, cask_installers: [installer]))
        .to eq([reinstalled_cask])
    end
  end

  it "reinstalls casks after an earlier failure in the same run" do
    installer = instance_double(Cask::Installer, cask:, prelude: nil, enqueue_downloads: nil,
                                                 enqueue_dependency_downloads: nil)
    allow(Cask::Installer).to receive(:new).and_return(installer)
    # A failure earlier in the run (e.g. a formula in the same `brew reinstall`)
    # must not stop the casks that are ready from being reinstalled.
    Homebrew.failed = true

    expect(installer).to receive(:install)

    described_class.reinstall_casks(cask)
  end

  it "allows reinstalling a non installed Cask", :aggregate_failures do
    expect(Cask::CaskLoader.from_path(cask_path("local-transmission-zip"))).not_to be_installed

    described_class.reinstall_casks(Cask::CaskLoader.load("local-transmission-zip"))
    expect(Cask::CaskLoader.from_path(cask_path("local-transmission-zip"))).to be_installed
  end
end
