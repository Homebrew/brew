# typed: strict
# frozen_string_literal: true

module Homebrew
  module Bundle
    class VscodeExtension
      sig { override.params(name: String, _options: Homebrew::Bundle::EntryOptions).returns(String) }
      def self.install_verb(name = "", _options = {})
        package_installed?(name) ? "Upgrading" : "Installing"
      end

      sig { override.params(_name: String, _options: Homebrew::Bundle::EntryOptions).returns(T::Boolean) }
      def self.batch_installable?(_name, _options = {})
        true
      end

      sig { override.params(entries: T::Array[Dsl::Entry], verbose: T::Boolean).returns(T::Boolean) }
      def self.install_batch!(entries, verbose: false)
        args = entries.flat_map { |entry| ["--install-extension", entry.name] }
        args << "--force" if entries.any? { |entry| package_installed?(entry.name) }

        Bundle.system(package_manager_executable!, *args, verbose:)
      end

      sig {
        override.params(
          name:       String,
          with:       T.nilable(T::Array[String]),
          no_upgrade: T::Boolean,
          verbose:    T::Boolean,
          _options:   Homebrew::Bundle::EntryOption,
        ).returns(T::Boolean)
      }
      def self.preinstall!(name, with: nil, no_upgrade: false, verbose: false, **_options)
        _ = with

        if !package_manager_installed? && Bundle.cask_installed?
          puts "Installing visual-studio-code. It is not currently installed." if verbose
          Bundle.system(HOMEBREW_BREW_FILE, "install", "--cask", "visual-studio-code", verbose:)
        end

        if package_installed?(name)
          return true unless no_upgrade

          puts "Skipping install of #{name} VSCode extension. It is already installed." if verbose
          return false
        end

        unless package_manager_installed?
          raise "Unable to install #{name} VSCode extension. VSCode is not installed."
        end

        true
      end

      sig {
        override.params(
          name:    String,
          with:    T.nilable(T::Array[String]),
          verbose: T::Boolean,
        ).returns(T::Boolean)
      }
      def self.install_package!(name, with: nil, verbose: false)
        _ = with

        Bundle.system(package_manager_executable!, "--install-extension", name,
                      *(package_installed?(name) ? ["--force"] : []), verbose:)
      end

      sig {
        override.params(
          name:       String,
          with:       T.nilable(T::Array[String]),
          preinstall: T::Boolean,
          no_upgrade: T::Boolean,
          verbose:    T::Boolean,
          force:      T::Boolean,
          _options:   Homebrew::Bundle::EntryOption,
        ).returns(T::Boolean)
      }
      def self.install!(name, with: nil, preinstall: true, no_upgrade: false, verbose: false, force: false,
                        **_options)
        _ = with
        _ = no_upgrade
        _ = force

        return true unless preinstall

        puts "#{install_verb(name)} #{name} VSCode extension." if verbose
        return false unless install_package!(name, verbose:)

        package = T.cast(package_record(name), String)
        installed_extensions << package unless installed_extensions.include?(package)
        if @extensions
          @extensions << package unless @extensions.include?(package)
        else
          @extensions = [package]
        end

        true
      end
    end
  end
end
