# typed: strict
# frozen_string_literal: true

module Homebrew
  module Bundle
    class Extension
      # Whether an installed package has an available upgrade.
      sig {
        params(_name: String, with: T.nilable(T::Array[String]), source: T.nilable(String)).returns(T::Boolean)
      }
      def self.package_outdated?(_name, with: nil, source: nil)
        false
      end

      sig { params(name: String, with: T.nilable(T::Array[String])).returns(Object) }
      def self.package_record(name, with: nil)
        _ = with

        name
      end

      sig { params(name: String, with: T.nilable(T::Array[String])).returns(T::Boolean) }
      def self.package_installed?(name, with: nil)
        installed_packages.include?(package_record(name, with:))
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
        ensure_package_manager_installed!(name, verbose:)

        if package_installed?(name, with:)
          return true if !no_upgrade && package_outdated?(name, with:)

          puts "Skipping install of #{name} #{package_description}. It is already installed." if verbose
          return false
        end

        true
      end

      sig { params(name: String, verbose: T::Boolean).void }
      def self.ensure_package_manager_installed!(name, verbose: false)
        return if package_manager_installed?

        puts "Installing #{package_manager_name}. It is not currently installed." if verbose
        Bundle.system(HOMEBREW_BREW_FILE, "install", "--formula", package_manager_name, verbose:)
        # `formula_versions_from_env` consumes the env vars once at startup, so
        # keep the cached values across reset when bootstrapping a manager.
        formula_versions_from_env = T.let(
          Bundle.formula_versions_from_env_cache,
          T.nilable(T::Hash[String, String]),
        )
        upgrade_formulae = Bundle.upgrade_formulae
        Bundle.reset!
        Bundle.formula_versions_from_env_cache = formula_versions_from_env
        Bundle.upgrade_formulae = upgrade_formulae.join(",")
        reset!
        return if package_manager_installed?

        raise "Unable to install #{name} #{package_description}. " \
              "#{package_manager_name} installation failed."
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
        _ = no_upgrade
        _ = force

        return true unless preinstall

        puts "Installing #{name} #{package_description}." if verbose
        return false unless install_package!(name, with:, verbose:)

        package = package_record(name, with:)
        installed_packages << package unless installed_packages.include?(package)
        packages << package unless packages.include?(package)
        true
      end

      sig { override.params(package: Object, no_upgrade: T::Boolean).returns(String) }
      def failure_reason(package, no_upgrade:)
        action = if !no_upgrade && installed_and_up_to_date?(package, no_upgrade: true)
          "upgraded"
        else
          "installed"
        end
        "#{self.class.check_label} #{self.class.dump_name(package)} needs to be #{action}."
      end

      sig { override.params(package: Object, no_upgrade: T::Boolean).returns(T::Boolean) }
      def installed_and_up_to_date?(package, no_upgrade: false)
        self.class.package_installed?(self.class.dump_name(package), with: self.class.dump_with(package)) &&
          (no_upgrade || !self.class.package_outdated?(self.class.dump_name(package),
                                                       with: self.class.dump_with(package)))
      end

      sig {
        overridable.params(
          name:    String,
          with:    T.nilable(T::Array[String]),
          verbose: T::Boolean,
        ).returns(T::Boolean)
      }
      def self.install_package!(name, with: nil, verbose: false)
        _ = name
        _ = with
        _ = verbose

        raise NotImplementedError, "#{self} must override `install_package!` or `install!`."
      end
    end
  end
end
