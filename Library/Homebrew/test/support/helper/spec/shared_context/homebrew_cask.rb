# typed: true
# frozen_string_literal: true

require "cask/config"
require "cask/cache"

require "test/support/helper/cask/install_helper"
require "test/support/helper/cask/never_sudo_system_command"

module Cask
  class Config
    DEFAULT_DIRS_PATHNAMES = {
      appdir:               Pathname(TEST_TMPDIR)/"cask-appdir",
      appimagedir:          Pathname(TEST_TMPDIR)/"cask-appimagedir",
      keyboard_layoutdir:   Pathname(TEST_TMPDIR)/"cask-keyboard-layoutdir",
      prefpanedir:          Pathname(TEST_TMPDIR)/"cask-prefpanedir",
      qlplugindir:          Pathname(TEST_TMPDIR)/"cask-qlplugindir",
      mdimporterdir:        Pathname(TEST_TMPDIR)/"cask-mdimporter",
      dictionarydir:        Pathname(TEST_TMPDIR)/"cask-dictionarydir",
      fontdir:              Pathname(TEST_TMPDIR)/"cask-fontdir",
      colorpickerdir:       Pathname(TEST_TMPDIR)/"cask-colorpickerdir",
      servicedir:           Pathname(TEST_TMPDIR)/"cask-servicedir",
      input_methoddir:      Pathname(TEST_TMPDIR)/"cask-input_methoddir",
      internet_plugindir:   Pathname(TEST_TMPDIR)/"cask-internet_plugindir",
      audio_unit_plugindir: Pathname(TEST_TMPDIR)/"cask-audio_unit_plugindir",
      vst_plugindir:        Pathname(TEST_TMPDIR)/"cask-vst_plugindir",
      vst3_plugindir:       Pathname(TEST_TMPDIR)/"cask-vst3_plugindir",
      screen_saverdir:      Pathname(TEST_TMPDIR)/"cask-screen_saverdir",
    }.freeze

    remove_const :DEFAULT_DIRS
    DEFAULT_DIRS = DEFAULT_DIRS_PATHNAMES.transform_values(&:to_s).freeze
  end
end

if OS.linux?
  OS::Linux::Cask::Config::ClassMethods.module_eval do
    const_set(:DEFAULT_DIRS, ::Cask::Config::DEFAULT_DIRS.slice(*remove_const(:DEFAULT_DIRS).keys).freeze)
  end
end

TEST_CASK_FIXTURE_DIR = (Pathname(TEST_TMPDIR)/"fixture-casks").freeze

# These shared contexts starting with `when` don't make sense.
RSpec.shared_context "Homebrew Cask" do # rubocop:disable RSpec/ContextWording
  T.bind(self, T.class_of(RSpec::Core::ExampleGroup))

  # Expand test constants once so queries can read literal URLs without executing Ruby.
  unless TEST_CASK_FIXTURE_DIR.directory?
    source_dir = TEST_FIXTURE_DIR/"cask/Casks"
    source_dir.glob("**/*.rb").each do |path|
      next if path.dirname.basename.to_s == "outdated"

      target = TEST_CASK_FIXTURE_DIR/path.relative_path_from(source_dir)
      target.dirname.mkpath
      target.write(path.read.gsub("\#{TEST_FIXTURE_DIR}") { TEST_FIXTURE_DIR.to_s })
    end
  end

  around do |example|
    third_party_tap = Tap.fetch("third-party", "tap")

    begin
      Cask::Config::DEFAULT_DIRS_PATHNAMES.each_value(&:mkpath)

      CoreCaskTap.instance.tap do |tap|
        TEST_CASK_FIXTURE_DIR.glob("**/*.rb").group_by(&:dirname).each do |dir, paths|
          FileUtils.ln_sf paths, (tap.cask_dir/dir.relative_path_from(TEST_CASK_FIXTURE_DIR)).tap(&:mkpath)
        end

        tap.clear_cache
      end

      third_party_tap.tap do |tap|
        tap.path.parent.mkpath
        FileUtils.ln_sf TEST_FIXTURE_DIR/"third-party", tap.path

        tap.clear_cache
      end

      example.run
    ensure
      FileUtils.rm_rf Cask::Config::DEFAULT_DIRS_PATHNAMES.values
      FileUtils.rm_rf [Cask::Config.new.binarydir, Cask::Caskroom.path, Cask::Cache.path]
      FileUtils.rm_rf CoreCaskTap.instance.path
      FileUtils.rm_rf third_party_tap.path
      FileUtils.rm_rf third_party_tap.path.parent
    end
  end
end

RSpec.shared_context "with a cask installed from a third-party tap" do
  let(:fork_name) { "third-party/tap/pharo" }

  before do
    Homebrew::SimulateSystem.os = :sonoma
    ENV["HOMEBREW_NO_INSTALL_FROM_API"] = "1"
    core_path = CoreCaskTap.instance.new_cask_path("pharo")
    core_path.dirname.mkpath
    core_path.write <<~RUBY
      cask "pharo" do
        version "1.0"
        sha256 :no_check
        url "https://example.com/pharo.zip"
        desc "Core cask"
        app "Pharo.app"
      end
    RUBY
    CoreCaskTap.instance.clear_cache
    Homebrew::Trust.trust!(:cask, fork_name)
    InstallHelper.stub_cask_installation(Cask::CaskLoader.load(fork_name))
  end
end

RSpec.configure do |config|
  config.include_context "Homebrew Cask", :cask
end
