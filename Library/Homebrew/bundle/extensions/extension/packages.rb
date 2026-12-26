# typed: strict
# frozen_string_literal: true

module Homebrew
  module Bundle
    class Extension
      sig { abstract.void }
      def self.reset!; end

      sig { abstract.returns(T::Array[T.untyped]) }
      def self.packages; end

      sig { abstract.returns(T::Array[T.untyped]) }
      def self.installed_packages; end

      sig { params(package: Object).returns(String) }
      def self.dump_entry(package)
        quoted_name = quote(dump_name(package))
        line = "#{type} #{quoted_name}"
        with = dump_with(package)
        return line if with.blank?

        formatted_with = with.map { |requirement| quote(requirement) }.join(", ")
        "#{line}, with: [#{formatted_with}]"
      end

      sig { params(value: String).returns(String) }
      def self.quote(value)
        value.inspect
      end

      sig { params(package: Object).returns(String) }
      def self.dump_name(package)
        package.to_s
      end

      sig { params(_package: Object).returns(T.nilable(T::Array[String])) }
      def self.dump_with(_package)
        nil
      end

      sig { override.returns(String) }
      def self.dump
        packages.map { |package| dump_entry(package) }.join("\n")
      end

      sig { params(describe: T::Boolean, no_restart: T::Boolean).returns(String) }
      def self.dump_output(describe: false, no_restart: false)
        _ = describe
        _ = no_restart

        dump
      end

      sig {
        params(
          entries:             T::Array[Dsl::Entry],
          exit_on_first_error: T::Boolean,
          no_upgrade:          T::Boolean,
          verbose:             T::Boolean,
        ).returns(T::Array[String])
      }
      def self.check(entries, exit_on_first_error: false, no_upgrade: false, verbose: false)
        new.find_actionable(entries, exit_on_first_error:, no_upgrade:, verbose:)
      end

      sig { params(entries: T::Array[Dsl::Entry]).returns(T::Array[String]) }
      def self.cleanup_items(entries)
        return [].freeze unless package_manager_installed?

        kept_packages = entries.filter_map do |entry|
          entry.name if entry.type == type
        end

        return [].freeze if kept_packages.empty?

        installed_names = packages.map { |pkg| dump_name(pkg) }
        installed_names - kept_packages
      end

      sig { params(item: String).returns(String) }
      def self.cleanup_item_name(item)
        item
      end

      sig { returns(Symbol) }
      def self.legacy_check_step
        :registered_extensions_to_install
      end

      sig { params(items: T::Array[String]).void }
      def self.cleanup!(items)
        executable = package_manager_executable
        if executable.nil?
          ofail "Failed to uninstall #{banner_name}: executable not found" unless items.empty?
          return
        end

        successes = with_env(package_manager_env(executable)) do
          items.count do |item|
            success = uninstall_package!(item, executable:)
            ofail "Failed to uninstall #{banner_name}: #{cleanup_item_name(item)}" unless success
            success
          end
        end
        package_count = Utils.pluralize(package_description, successes, include_count: true)
        puts "Uninstalled #{package_count}"
      end

      sig { params(name: String, executable: Pathname).returns(T::Boolean) }
      def self.uninstall_package!(name, executable: Pathname.new(""))
        raise NotImplementedError, "#{self} must override `uninstall_package!` or `cleanup!`."
      end
    end
  end
end
