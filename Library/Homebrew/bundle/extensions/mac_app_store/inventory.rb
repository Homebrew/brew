# typed: strict
# frozen_string_literal: true

module Homebrew
  module Bundle
    class MacAppStore
      sig { returns(T::Array[[String, String]]) }
      def self.apps
        apps = @apps
        return apps if apps

        @apps = if (mas = package_manager_executable)
          command_output(mas, args: ["list"]).split("\n").filter_map do |app|
            app_details = app.match(/\A\s*(?<id>\d+)\s+(?<name>.*?)\s+\(?(?<version>[\d.]*)\)?\Z/)
            next if app_details.nil?

            id = app_details[:id]
            name = app_details[:name]
            next if id.nil? || name.nil?

            # Only add the application details should we have a valid match.
            # Strip unprintable characters
            [id, name.gsub(/[[:cntrl:]]|\p{C}/, "")]
          end
        end
        return [] if @apps.nil?

        @apps
      end

      sig { returns(T::Array[String]) }
      def self.app_ids
        apps.map(&:first)
      end

      sig { override.returns(T::Array[App]) }
      def self.packages
        packages = @packages
        return packages if packages

        @packages = apps.sort_by { |_, name| name.downcase }.map { |id, name| App.new(id:, name:) }
      end

      sig { override.returns(T::Array[App]) }
      def self.installed_packages
        packages
      end

      sig { returns(T::Array[String]) }
      def self.installed_app_ids
        installed_app_ids = @installed_app_ids
        return installed_app_ids if installed_app_ids

        @installed_app_ids = app_ids
      end

      sig { override.params(package: Object).returns(String) }
      def self.dump_entry(package)
        app = T.cast(package, App)
        "mas #{quote(app.name)}, id: #{app.id}"
      end

      sig { params(app: App).returns(String) }
      def self.cleanup_item(app)
        JSON.generate("id" => app.id, "name" => app.name)
      end

      sig { override.params(item: String).returns(String) }
      def self.cleanup_item_name(item)
        app = parse_cleanup_item(item)
        "#{app.name} (#{app.id})"
      end

      sig { override.params(entries: T::Array[Dsl::Entry]).returns(T::Array[String]) }
      def self.cleanup_items(entries)
        return [].freeze unless package_manager_installed?

        kept_app_ids = entries.filter_map do |entry|
          entry.options[:id].to_s if entry.type == type
        end
        return [].freeze if kept_app_ids.empty?

        packages.reject { |app| app.id.to_i.zero? || kept_app_ids.any? { |id| app.id.to_i == id.to_i } }
                .map { |app| cleanup_item(app) }
      end

      sig { override.params(name: String, executable: Pathname).returns(T::Boolean) }
      def self.uninstall_package!(name, executable: Pathname.new(""))
        Bundle.system(executable, "uninstall", parse_cleanup_item(name).id, verbose: false)
      end

      sig { params(id: Integer).returns(T::Boolean) }
      def self.app_id_installed?(id)
        installed_app_ids.any? { |app_id| app_id.to_i == id }
      end

      sig { params(id: Integer).returns(T::Boolean) }
      def self.app_id_upgradable?(id)
        outdated_app_ids.any? { |app_id| app_id.to_i == id }
      end

      sig { params(id: Integer, no_upgrade: T::Boolean).returns(T::Boolean) }
      def self.app_id_installed_and_up_to_date?(id, no_upgrade: false)
        return false unless app_id_installed?(id)
        return true if no_upgrade

        !app_id_upgradable?(id)
      end

      sig { returns(T::Array[String]) }
      def self.outdated_app_ids
        outdated_app_ids = @outdated_app_ids
        return outdated_app_ids if outdated_app_ids

        @outdated_app_ids = if (mas = package_manager_executable)
          command_output(mas, args: ["outdated"]).split("\n").map do |line|
            app_id, _details = line.split(" ", 2)
            app_id.to_s
          end
        end
        return [] if @outdated_app_ids.nil?

        @outdated_app_ids
      end
    end
  end
end
