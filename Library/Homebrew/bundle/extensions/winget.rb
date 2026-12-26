# typed: strict
# frozen_string_literal: true

require "bundle/extensions/extension"
require "json"
require "tempfile"
require "utils/popen"

module Homebrew
  module Bundle
    # Support dumping and installing Windows packages through WinGet from WSL.
    class Winget < Extension
      # Parsed WinGet package details.
      class App < T::Struct
        const :id, String
        const :name, String
        const :source, String
      end

      DEFAULT_SOURCE = "winget"
      SOURCES = T.let([DEFAULT_SOURCE, "msstore"].freeze, T::Array[String])
      ELEVATED_INSTALL_FAILURE_PATTERNS = T.let([
        /Installer failed with exit code:\s*1603/i,
        /\b(?:admin|administrator|elevat|UAC)\b/i,
      ].freeze, T::Array[Regexp])
      INSTALLER_UI_FAILURE_PATTERNS = T.let([
        /\b(?:interactive|user input|user cancelled)\b/i,
      ].freeze, T::Array[Regexp])
      INTERNAL_PACKAGE_PATTERNS = T.let([
        /\AApp Installer\z/i,
        /\A9NBLGGH4NNS1\z/i,
        /\AMicrosoft Store\z/i,
        /\AStore Experience Host\z/i,
        /\AWindows (?:Feature|Web) Experience Pack\z/i,
        /\AMicrosoft Edge WebView2 Runtime\z/i,
        /\AMicrosoft Visual C\+\+/i,
        /\AWindows App Runtime/i,
        /\AMicrosoft\.(?:AppInstaller|DesktopAppInstaller|DirectX|DotNet|Edge|EdgeWebView2Runtime|GameInput)\b/i,
        /\AMicrosoft\.(?:HEVCVideoExtension|NET\.Native|RawImageExtension)\b/i,
        /\AMicrosoft\.(?:OneDrive|WSL)\z/i,
        /\AMicrosoft\.(?:Services\.Store\.Engagement|StorePurchaseApp|UI\.Xaml|VCLibs|WindowsAppRuntime)\b/i,
        /\AMicrosoft\.(?:WindowsStore|WebMediaExtensions|WebpImageExtension|VP9VideoExtensions)\b/i,
        /\AMicrosoft\.VCRedist\./i,
        /\ANvidia\.PhysX\z/i,
      ].freeze, T::Array[Regexp])

      NO_APPLICATIONS_FOUND = 0x8A150014
      private_constant :NO_APPLICATIONS_FOUND

      sig { override.returns(Symbol) }
      def self.type = :winget

      sig { override.returns(String) }
      def self.check_label = "WinGet Package"

      sig { override.returns(String) }
      def self.banner_name = "WinGet packages"

      sig { override.params(description: String).returns(String) }
      def self.switch_description(description)
        "#{super} Note: WSL only."
      end

      sig { override.returns(T::Boolean) }
      def self.add_supported?
        false
      end

      sig { override.returns(T.nilable(String)) }
      def self.cleanup_heading
        banner_name
      end

      sig { override.params(name: String, options: Homebrew::Bundle::EntryInputOptions).returns(Dsl::Entry) }
      def self.entry(name, options = {})
        unknown_options = options.keys - [:id, :source]
        raise "unknown options(#{unknown_options.inspect}) for winget" if unknown_options.present?

        id = options.fetch(:id, name)
        raise "options[:id](#{id.inspect}) should be a String object" unless id.is_a?(String)

        source = options.fetch(:source, DEFAULT_SOURCE)
        raise "options[:source](#{source.inspect}) should be a String object" unless source.is_a?(String)
        unless SOURCES.include?(source)
          raise "options[:source](#{source.inspect}) should be one of #{SOURCES.inspect}"
        end

        Dsl::Entry.new(type, name, id:, source:)
      end

      sig { override.void }
      def self.reset!
        @apps = T.let(nil, T.nilable(T::Array[App]))
        @packages = T.let(nil, T.nilable(T::Array[App]))
        @installed_app_records = T.let(nil, T.nilable(T::Array[[String, String]]))
      end

      sig { override.params(entries: T::Array[Dsl::Entry]).returns(T::Array[Object]) }
      def format_checkable(entries)
        checkable_entries(entries).map do |entry|
          App.new(id: T.cast(entry.options.fetch(:id), String), name: entry.name,
                  source: T.cast(entry.options.fetch(:source), String))
        end
      end

      sig { override.params(package: Object, no_upgrade: T::Boolean).returns(T::Boolean) }
      def installed_and_up_to_date?(package, no_upgrade: false)
        app = T.cast(package, App)
        self.class.app_installed?(app.id, source: app.source) &&
          (no_upgrade || !self.class.package_outdated?(app.id, source: app.source))
      end
    end

    require_relative "winget/inventory"
    require_relative "winget/windows"
    require_relative "winget/packages"
    require_relative "winget/installation"
  end
end
