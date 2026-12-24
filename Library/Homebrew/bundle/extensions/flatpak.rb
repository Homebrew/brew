# typed: strict
# frozen_string_literal: true

require "bundle/extensions/extension"

module Homebrew
  module Bundle
    class Flatpak < Extension
      Package = T.type_alias { { name: String, remote: String, remote_url: T.nilable(String) } }

      sig { override.returns(Symbol) }
      def self.type = :flatpak

      sig { override.returns(String) }
      def self.check_label = "Flatpak"

      sig { override.returns(String) }
      def self.banner_name = "Flatpak packages"

      sig { override.params(description: String).returns(String) }
      def self.switch_description(description)
        "#{super} Note: Linux only."
      end

      sig { override.returns(T.nilable(String)) }
      def self.cleanup_heading
        "flatpaks"
      end

      sig { override.params(name: String, options: Homebrew::Bundle::EntryInputOptions).returns(Dsl::Entry) }
      def self.entry(name, options = {})
        unknown_options = options.keys - [:remote, :url]
        raise "unknown options(#{unknown_options.inspect}) for flatpak" if unknown_options.present?

        remote = options[:remote]
        url = options[:url]
        if !remote.nil? && !remote.is_a?(String)
          raise "options[:remote](#{remote.inspect}) should be a String object"
        end
        raise "options[:url](#{url.inspect}) should be a String object" if !url.nil? && !url.is_a?(String)

        # Validate: url: can only be used with a named remote (not a URL remote)
        if url && remote&.start_with?("http://", "https://")
          raise "url: parameter cannot be used when remote: is already a URL"
        end

        normalized_options = {}
        normalized_options[:remote] = remote || "flathub"
        normalized_options[:url] = url if url

        Dsl::Entry.new(type, name, normalized_options)
      end

      sig { override.void }
      def self.reset!
        @packages = T.let(nil, T.nilable(T::Array[String]))
        @packages_with_remotes = T.let(nil, T.nilable(T::Array[Package]))
        @remote_urls = T.let(nil, T.nilable(T::Hash[String, String]))
        @installed_packages = T.let(nil, T.nilable(T::Array[Package]))
      end

      sig { override.params(package: Object).returns(String) }
      def self.dump_entry(package)
        package = T.cast(package, Package)
        remote = package[:remote]
        remote_url = package[:remote_url]
        name = package[:name]

        if remote == "flathub"
          # Tier 1: Don't specify remote for flathub (default)
          "flatpak #{quote(name)}"
        elsif remote&.end_with?("-origin")
          # Tier 2: Single-app remote - dump with URL only
          if remote_url.present?
            "flatpak #{quote(name)}, remote: #{quote(remote_url)}"
          else
            # Fallback if URL not available (shouldn't happen for -origin remotes)
            "flatpak #{quote(name)}, remote: #{quote(remote)}"
          end
        elsif remote_url.present?
          # Tier 3: Named shared remote - dump with name and URL
          "flatpak #{quote(name)}, remote: #{quote(remote)}, url: #{quote(remote_url)}"
        else
          # Named remote without URL (user-defined or system remote)
          "flatpak #{quote(name)}, remote: #{quote(remote)}"
        end
      end

      sig { override.params(entries: T::Array[Dsl::Entry]).returns(T::Array[Object]) }
      def format_checkable(entries)
        checkable_entries(entries).map do |entry|
          { name: entry.name, options: entry.options }
        end
      end

      sig { override.params(package: Object, no_upgrade: T::Boolean).returns(String) }
      def failure_reason(package, no_upgrade:)
        name = if package.is_a?(Hash)
          package[:name]
        else
          package
        end
        action = if !no_upgrade && installed_and_up_to_date?(package, no_upgrade: true)
          "upgraded"
        else
          "installed"
        end
        "#{self.class.check_label} #{name} needs to be #{action}."
      end

      sig { override.params(package: Object, no_upgrade: T::Boolean).returns(T::Boolean) }
      def installed_and_up_to_date?(package, no_upgrade: false)
        return super unless package.is_a?(Hash)

        flatpak = package
        name = T.cast(flatpak[:name], String)
        options = T.cast(flatpak[:options], T::Hash[Symbol, String])
        remote = options.fetch(:remote, "flathub")
        url = options[:url]

        # 3-tier remote handling:
        # - Tier 1: Named remote → check with that remote name
        # - Tier 2: URL only → resolve to single-app remote name (<app-id>-origin)
        # - Tier 3: URL + name → check with the named remote
        actual_remote = if url.blank? && remote.start_with?("http://", "https://")
          # Tier 2: URL only - resolve to single-app remote name
          # (.flatpakref - check by name only since remote name varies)
          return super(name, no_upgrade:) if remote.end_with?(".flatpakref")

          self.class.generate_single_app_remote_name(name)
        else
          # Tier 1 (named remote) and Tier 3 (named remote with URL) both use the remote name
          remote
        end

        self.class.package_installed?(name, remote: actual_remote) &&
          (no_upgrade || !self.class.package_outdated?(name))
      end
    end

    require_relative "flatpak/packages"
    require_relative "flatpak/installation"
    require_relative "flatpak/remotes"
  end
end
