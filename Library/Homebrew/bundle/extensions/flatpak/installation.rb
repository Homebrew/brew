# typed: strict
# frozen_string_literal: true

module Homebrew
  module Bundle
    class Flatpak
      sig {
        override.params(
          _name:   String,
          options: Homebrew::Bundle::EntryOptions,
        ).returns(T::Boolean)
      }
      def self.batch_installable?(_name, options = {})
        !T.cast(options.fetch(:remote, "flathub"), String).start_with?("http://", "https://")
      end

      sig { override.params(entries: T::Array[Dsl::Entry], verbose: T::Boolean).returns(T::Boolean) }
      def self.install_batch!(entries, verbose: false)
        flatpak = package_manager_executable
        unless flatpak
          $stderr.puts "flatpak is not installed. Install it with your distribution's package manager."
          return false
        end
        flatpak = flatpak.to_s

        upgrades, entries = entries.partition { |entry| package_installed?(entry.name) }
        success = upgrades.empty? || Bundle.system(flatpak, "update", "-y", "--noninteractive",
                                                   *upgrades.map(&:name), verbose:)
        entries.group_by { |entry| [entry.options.fetch(:remote, "flathub"), entry.options[:url]] }
               .each do |(remote, url), remote_entries|
          remote = T.cast(remote, String)
          ensure_named_remote_exists!(flatpak, remote, T.cast(url, String), verbose:) if url
          installed = Bundle.system(flatpak, "install", "-y", "--system", remote,
                                    *remote_entries.map(&:name), verbose:)
          success &&= installed
        end
        success
      end

      sig {
        override.params(
          name:       String,
          with:       T.nilable(T::Array[String]),
          no_upgrade: T::Boolean,
          verbose:    T::Boolean,
          remote:     String,
          url:        T.nilable(String),
          _options:   Homebrew::Bundle::EntryOption,
        ).returns(T::Boolean)
      }
      def self.preinstall!(name, with: nil, no_upgrade: false, verbose: false, remote: "flathub", url: nil,
                           **_options)
        _ = with
        _ = url

        return true unless package_manager_installed?

        # Check if package is installed at all (regardless of remote)
        if package_installed?(name)
          return true if !no_upgrade && package_outdated?(name)

          puts "Skipping install of #{name} Flatpak. It is already installed." if verbose
          return false
        end

        true
      end

      sig {
        override.params(
          name:       String,
          with:       T.nilable(T::Array[String]),
          preinstall: T::Boolean,
          no_upgrade: T::Boolean,
          verbose:    T::Boolean,
          force:      T::Boolean,
          remote:     String,
          url:        T.nilable(String),
          _options:   Homebrew::Bundle::EntryOption,
        ).returns(T::Boolean)
      }
      def self.install!(name, with: nil, preinstall: true, no_upgrade: false, verbose: false, force: false,
                        remote: "flathub", url: nil, **_options)
        _ = with
        _ = no_upgrade
        _ = force

        return true unless preinstall

        flatpak = package_manager_executable
        if flatpak.nil?
          $stderr.puts "flatpak is not installed. Install it with your distribution's package manager."
          return false
        end
        flatpak = flatpak.to_s
        if package_installed?(name)
          return Bundle.system(flatpak, "update", "-y", "--noninteractive", name, verbose:)
        end

        # 3-tier remote handling:
        # - Tier 1: no URL → use named remote (default: flathub)
        # - Tier 2: URL only → single-app remote (<app-id>-origin)
        # - Tier 3: URL + name → named shared remote

        if url.present?
          # Tier 3: Named remote with URL - create shared remote
          puts "Installing #{name} Flatpak from #{remote} (#{url}). It is not currently installed." if verbose
          ensure_named_remote_exists!(flatpak, remote, url, verbose:)
          actual_remote = remote
        elsif remote.start_with?("http://", "https://")
          if remote.end_with?(".flatpakref")
            # .flatpakref files - install directly (Flatpak handles single-app remote natively)
            puts "Installing #{name} Flatpak from #{remote}. It is not currently installed." if verbose
            return install_flatpakref!(flatpak, name, remote, verbose:)
          else
            # Tier 2: URL only - create single-app remote
            actual_remote = generate_single_app_remote_name(name)
            if verbose
              puts "Installing #{name} Flatpak from #{actual_remote} (#{remote}). It is not currently installed."
            end
            ensure_single_app_remote_exists!(flatpak, actual_remote, remote, verbose:)
          end
        else
          # Tier 1: Named remote (default: flathub)
          puts "Installing #{name} Flatpak from #{remote}. It is not currently installed." if verbose
          actual_remote = remote
        end

        # Install from the remote
        return false unless Bundle.system(flatpak, "install", "-y", "--system", actual_remote, name, verbose:)

        package = { name:, remote: actual_remote, remote_url: url }
        packages_with_remotes = @packages_with_remotes || []
        packages_with_remotes << package
        @packages_with_remotes = packages_with_remotes
        @installed_packages = packages_with_remotes.dup
        @packages = packages_with_remotes.map { |pkg| pkg[:name] }
        true
      end
    end
  end
end
