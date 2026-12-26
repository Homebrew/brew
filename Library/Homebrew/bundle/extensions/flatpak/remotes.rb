# typed: strict
# frozen_string_literal: true

module Homebrew
  module Bundle
    class Flatpak
      # Install from a .flatpakref file (Tier 2 variant - Flatpak handles single-app remote natively)
      sig { params(flatpak: String, name: String, url: String, verbose: T::Boolean).returns(T::Boolean) }
      def self.install_flatpakref!(flatpak, name, url, verbose:)
        return false unless Bundle.system(flatpak, "install", "-y", "--system", url, verbose:)

        # Get the actual remote name used by Flatpak
        output = command_output(flatpak, args: ["list", "--app", "--columns=application,origin"])
        installed_line = output.each_line(chomp: true).find { |line| line.start_with?(name) }
        _application, actual_remote = installed_line&.split("\t")
        actual_remote ||= "#{name}-origin"
        package = { name:, remote: actual_remote, remote_url: nil }
        packages_with_remotes = @packages_with_remotes || []
        packages_with_remotes << package
        @packages_with_remotes = packages_with_remotes
        @installed_packages = packages_with_remotes.dup
        @packages = packages_with_remotes.map { |pkg| pkg[:name] }
        true
      rescue ErrorDuringExecution
        reset!
        opoo "Flatpak installation succeeded, but inventory refresh failed. " \
             "Run Bundle again to rediscover installed applications."
        raise
      end

      # Generate a single-app remote name (Tier 2)
      # Pattern: <app-id>-origin (matches Flatpak's native behavior for .flatpakref)
      sig { params(app_id: String).returns(String) }
      def self.generate_single_app_remote_name(app_id)
        "#{app_id}-origin"
      end

      # Ensure a single-app remote exists (Tier 2)
      # Safe to replace if URL differs since it's isolated per-app
      sig { params(flatpak: String, remote_name: String, url: String, verbose: T::Boolean).void }
      def self.ensure_single_app_remote_exists!(flatpak, remote_name, url, verbose:)
        existing_url = get_remote_url(flatpak, remote_name)

        if existing_url && existing_url != url
          # Single-app remote with different URL - safe to replace
          puts "Replacing single-app remote #{remote_name} (URL changed)" if verbose
          Bundle.system(flatpak, "remote-delete", "--system", "--force", remote_name, verbose:)
          existing_url = nil
        end

        return if existing_url

        puts "Adding single-app remote #{remote_name} from #{url}" if verbose
        add_remote!(flatpak, remote_name, url, verbose:)
      end

      # Ensure a named shared remote exists (Tier 3)
      # Warn but don't change if URL differs (user explicitly named it)
      sig { params(flatpak: String, remote_name: String, url: String, verbose: T::Boolean).void }
      def self.ensure_named_remote_exists!(flatpak, remote_name, url, verbose:)
        existing_url = get_remote_url(flatpak, remote_name)

        if existing_url && existing_url != url
          # Named remote with different URL - warn but don't change (user explicitly named it)
          puts "Warning: Remote '#{remote_name}' exists with different URL (#{existing_url}), using existing"
          return
        end

        return if existing_url

        puts "Adding named remote #{remote_name} from #{url}" if verbose
        add_remote!(flatpak, remote_name, url, verbose:)
      end

      # Get URL for an existing remote, or nil if not found
      sig { params(flatpak: String, remote_name: String).returns(T.nilable(String)) }
      def self.get_remote_url(flatpak, remote_name)
        output = command_output(flatpak, args: ["remote-list", "--system", "--columns=name,url"])
        output.each_line(chomp: true) do |line|
          name, url = line.split("\t")
          return url if name == remote_name
        end
        nil
      end

      # Add a remote with appropriate flags
      sig { params(flatpak: String, remote_name: String, url: String, verbose: T::Boolean).returns(T::Boolean) }
      def self.add_remote!(flatpak, remote_name, url, verbose:)
        if url.end_with?(".flatpakrepo")
          Bundle.system(flatpak, "remote-add", "--if-not-exists", "--system", remote_name, url, verbose:)
        else
          # For bare repository URLs, add with --no-gpg-verify for user repos
          Bundle.system(
            flatpak, "remote-add", "--if-not-exists", "--system", "--no-gpg-verify", remote_name, url, verbose:
          )
        end
      end
    end
  end
end
