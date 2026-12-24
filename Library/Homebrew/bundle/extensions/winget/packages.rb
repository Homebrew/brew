# typed: strict
# frozen_string_literal: true

module Homebrew
  module Bundle
    class Winget
      sig { override.returns(T::Array[App]) }
      def self.packages
        packages = @packages
        return packages if packages

        @packages = apps.reject { |app| internal_package?(app) }
                        .sort_by { |app| [SOURCES.index(app.source) || SOURCES.length, app.name.downcase] }
      end

      sig { override.returns(T::Array[App]) }
      def self.installed_packages
        apps
      end

      sig { params(app: App).returns(T::Boolean) }
      def self.internal_package?(app)
        INTERNAL_PACKAGE_PATTERNS.any? do |pattern|
          pattern.match?(app.id) || pattern.match?(app.name)
        end
      end

      sig { returns(T::Array[[String, String]]) }
      def self.installed_app_records
        installed_app_records = @installed_app_records
        return installed_app_records if installed_app_records

        @installed_app_records = apps.map { |app| [app.id, app.source] }
      end

      sig { override.params(package: Object).returns(String) }
      def self.dump_name(package)
        T.cast(package, App).name
      end

      sig { override.params(package: Object).returns(String) }
      def self.dump_entry(package)
        app = T.cast(package, App)
        line = "winget #{quote(app.name)}"
        line += ", id: #{quote(app.id)}" if app.id != app.name
        return line if app.source == DEFAULT_SOURCE

        "#{line}, source: #{quote(app.source)}"
      end

      sig { params(app: App).returns(String) }
      def self.cleanup_item(app)
        JSON.generate("id" => app.id, "name" => app.name, "source" => app.source)
      end

      sig { params(item: String).returns(String) }
      def self.cleanup_item_name(item)
        app = parse_cleanup_item(item)
        return app.id if app.name == app.id && app.source == DEFAULT_SOURCE
        return "#{app.id} (#{app.source})" if app.name == app.id

        return "#{app.name} (#{app.id})" if app.source == DEFAULT_SOURCE

        "#{app.name} (#{app.id}, #{app.source})"
      end

      sig { override.params(entries: T::Array[Dsl::Entry]).returns(T::Array[String]) }
      def self.cleanup_items(entries)
        kept_apps = entries.filter_map do |entry|
          next if entry.type != type

          [entry.options.fetch(:id, entry.name).to_s, entry.options.fetch(:source, DEFAULT_SOURCE).to_s]
        end
        return [].freeze if kept_apps.empty?

        winget = package_manager_executable
        return [].freeze if winget.nil?

        cleanup_packages = SOURCES.flat_map { |source| exported_apps(winget, source:) }
                                  .reject { |app| internal_package?(app) }
                                  .sort_by do |app|
                                    [SOURCES.index(app.source) || SOURCES.length, app.name.downcase]
                                  end
        packages_to_cleanup = cleanup_packages.reject do |app|
          kept_apps.any? { |id, source| app.id.casecmp?(id) && app.source == source }
        end
        packages_to_cleanup.map { |app| cleanup_item(app) }
      end

      sig { override.params(name: String, executable: Pathname).returns(T::Boolean) }
      def self.uninstall_package!(name, executable: Pathname.new(""))
        app = parse_cleanup_item(name)
        Bundle.system(executable, "uninstall", "--id", app.id, "--exact", "--source", app.source,
                      "--accept-source-agreements", "--disable-interactivity", verbose: false)
      end

      sig { params(id: String, source: String).returns(T::Boolean) }
      def self.app_installed?(id, source:)
        installed_app_records.any? { |app_id, app_source| app_id.casecmp?(id) && app_source == source }
      end

      sig { params(item: String).returns(App) }
      def self.parse_cleanup_item(item)
        parsed = JSON.parse(item)
        raise TypeError, "Invalid WinGet cleanup item: #{item}" unless parsed.is_a?(Hash)

        id = parsed["id"]
        name = parsed["name"]
        source = parsed["source"]
        if !id.is_a?(String) || !name.is_a?(String) || !source.is_a?(String)
          raise TypeError, "Invalid WinGet cleanup item: #{item}"
        end

        App.new(id:, name:, source:)
      end
    end
  end
end
