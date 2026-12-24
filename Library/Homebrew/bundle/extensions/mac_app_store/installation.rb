# typed: strict
# frozen_string_literal: true

module Homebrew
  module Bundle
    class MacAppStore
      sig { override.params(_name: String, _options: Homebrew::Bundle::EntryOptions).returns(T::Boolean) }
      def self.batch_installable?(_name, _options = {})
        true
      end

      sig { override.params(entries: T::Array[Dsl::Entry], verbose: T::Boolean).returns(T::Boolean) }
      def self.install_batch!(entries, verbose: false)
        outdated_entries, fresh_entries = entries.partition do |entry|
          app_id_installed?(T.cast(entry.options.fetch(:id), Integer))
        end
        mas = package_manager_executable!
        upgraded = outdated_entries.empty? || Bundle.system(
          mas, "upgrade", *outdated_entries.map { |entry| entry.options.fetch(:id).to_s }, verbose:
        )
        fresh_installed = fresh_entries.empty? || Bundle.system(
          mas, "install", *fresh_entries.map { |entry| entry.options.fetch(:id).to_s }, verbose:
        ) || Bundle.system(mas, "get", *fresh_entries.map { |entry| entry.options.fetch(:id).to_s }, verbose:)
        !!(upgraded && fresh_installed)
      end

      sig {
        override.params(
          name:       String,
          id:         T.nilable(Integer),
          with:       T.nilable(T::Array[String]),
          no_upgrade: T::Boolean,
          verbose:    T::Boolean,
          options:    Homebrew::Bundle::EntryOption,
        ).returns(T::Boolean)
      }
      def self.preinstall!(name, id = nil, with: nil, no_upgrade: false, verbose: false, **options)
        _ = with
        id ||= T.cast(options[:id], T.nilable(Integer))
        raise ArgumentError, "missing keyword: id" if id.nil?

        unless package_manager_installed?
          puts "Installing mas. It is not currently installed." if verbose
          Bundle.system(HOMEBREW_BREW_FILE, "install", "mas", verbose:)
          raise "Unable to install #{name} app. mas installation failed." unless package_manager_installed?
        end

        if app_id_installed?(id) &&
           (no_upgrade || !app_id_upgradable?(id))
          puts "Skipping install of #{name} app. It is already installed." if verbose
          return false
        end

        true
      end

      sig {
        override.params(
          name:       String,
          id:         T.nilable(Integer),
          with:       T.nilable(T::Array[String]),
          preinstall: T::Boolean,
          no_upgrade: T::Boolean,
          verbose:    T::Boolean,
          force:      T::Boolean,
          options:    Homebrew::Bundle::EntryOption,
        ).returns(T::Boolean)
      }
      def self.install!(name, id = nil, with: nil, preinstall: true, no_upgrade: false, verbose: false, force: false,
                        **options)
        _ = with
        id ||= T.cast(options[:id], T.nilable(Integer))
        raise ArgumentError, "missing keyword: id" if id.nil?

        _ = no_upgrade
        _ = force

        return true unless preinstall

        mas = package_manager_executable!

        if app_id_installed?(id)
          puts "Upgrading #{name} app. It is installed but not up-to-date." if verbose
          return false unless Bundle.system(mas, "upgrade", id.to_s, verbose:)

          return true
        end

        puts "Installing #{name} app. It is not currently installed." if verbose
        installed = Bundle.system(mas, "install", id.to_s, verbose:) ||
                    Bundle.system(mas, "get", id.to_s, verbose:)
        return false unless installed

        apps << [id.to_s, name] unless apps.any? { |app_id, _app_name| app_id.to_i == id }
        packages << App.new(id: id.to_s, name:) unless packages.any? { |app| app.id.to_i == id }
        installed_app_ids << id.to_s unless installed_app_ids.include?(id.to_s)
        true
      end
    end
  end
end
