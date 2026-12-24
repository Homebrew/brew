# typed: strict
# frozen_string_literal: true

module Homebrew
  module Bundle
    class Winget
      sig { returns(T::Array[App]) }
      def self.apps
        apps = @apps
        return apps if apps

        @apps = if (winget = package_manager_executable)
          SOURCES.flat_map do |source|
            export_apps(winget, source:)
          end
        end
        return [] if @apps.nil?

        @apps
      end

      sig { params(winget: Pathname, source: String).returns(T::Array[App]) }
      def self.export_apps(winget, source:)
        exported = exported_apps(winget, source:)
        return [] if exported.empty?

        names = listed_app_names(winget, source:)
        exported.map do |app|
          App.new(id: app.id, name: names.fetch(app.id.downcase, app.name), source: app.source)
        end
      end

      sig { params(winget: Pathname, source: String).returns(T::Array[App]) }
      def self.exported_apps(winget, source:)
        Tempfile.create(["brew-bundle-winget", ".json"]) do |file|
          output_path = inventory_windows_path(file.path)
          powershell, script = prepare_inventory_command(
            winget, args: ["export", "--source", source, "--output", output_path,
                           "--accept-source-agreements", "--disable-interactivity"]
          )
          script += <<~POWERSHELL
            if ($nativeCode -eq #{NO_APPLICATIONS_FOUND}) {
              [System.IO.File]::WriteAllText(#{powershell_quote(output_path)}, '{"Sources":[]}',
                (New-Object System.Text.UTF8Encoding($false)))
              exit 0
            }
          POWERSHELL
          run_inventory_script(powershell, script)

          parse_export(File.read(file.path), source:)
        end
      end

      sig { params(winget: Pathname, source: String).returns(T::Hash[String, String]) }
      def self.listed_app_names(winget, source:)
        powershell, script = prepare_inventory_command(
          winget, args: ["list", "--source", source, "--accept-source-agreements",
                         "--disable-interactivity", "--nowarn"]
        )

        parse_list_names(run_inventory_script(powershell, script))
      end

      sig {
        override.params(name: String, with: T.nilable(T::Array[String]), source: T.nilable(String)).returns(T::Boolean)
      }
      def self.package_outdated?(name, with: nil, source: nil)
        powershell, script = prepare_inventory_command(
          package_manager_executable!,
          args: ["list", "--id", name, "--exact", "--source", source || DEFAULT_SOURCE,
                 "--upgrade-available", "--accept-source-agreements", "--disable-interactivity", "--nowarn"],
        )
        script += "if ($nativeCode -eq #{NO_APPLICATIONS_FOUND}) { exit 0 }\n"
        # The exact ID filter means any result table contains this app, regardless of the display language.
        run_inventory_script(powershell, script).lines.any? { |line| line.strip.match?(/\A-{3,}\z/) }
      end

      sig { params(output: String).returns(T::Hash[String, String]) }
      def self.parse_list_names(output)
        lines = output.encode("UTF-8", invalid: :replace, undef: :replace)
                      .delete("\r")
                      .lines(chomp: true)
        header_index = lines.index { |line| line.match?(/\bName\s+Id\s+Version\b/) }
        return {} if header_index.nil?

        header = lines[header_index]
        return {} if header.nil?

        header_start = header.index("Name")
        id_column = header.index("Id", header_start || 0)
        version_column = header.index("Version", header_start || 0)
        return {} if header_start.nil? || id_column.nil? || version_column.nil?

        lines.drop(header_index + 1).each_with_object({}) do |line, names|
          next if line.blank? || line[header_start..].to_s.match?(/\A-+\z/)

          name = line[header_start...id_column].to_s.strip
          id = line[id_column...version_column].to_s.strip
          names[id.downcase] = name if name.present? && id.present?
        end
      end

      sig { params(output: String, source: String).returns(T::Array[App]) }
      def self.parse_export(output, source:)
        export = JSON.parse(output)
        if !export.is_a?(Hash) || !export["Sources"].is_a?(Array)
          raise "Invalid WinGet export: expected Sources array"
        end

        export.fetch("Sources").flat_map do |source_export|
          if !source_export.is_a?(Hash) || !source_export["Packages"].is_a?(Array)
            raise "Invalid WinGet export: expected Packages array"
          end

          source_export.fetch("Packages").map do |package|
            id = package.is_a?(Hash) ? package["PackageIdentifier"] : nil
            raise "Invalid WinGet export: expected package identifier" if !id.is_a?(String) || id.blank?

            App.new(id:, name: id, source:)
          end
        end
      rescue JSON::ParserError
        raise "Invalid WinGet export: expected JSON"
      end
    end
  end
end
