# typed: strict
# frozen_string_literal: true

module Utils
  module Analytics
    class Influx
      sig {
        params(record: T::Hash[String, T.nilable(T.any(Integer, String))], category: Symbol,
               dimensions: CategoryDimensions, package_renames: T::Hash[String, String], all_core_formulae_json: T::Boolean)
          .returns(T.nilable(String))
      }
      def record_dimension(record, category, dimensions, package_renames:, all_core_formulae_json: false)
        dimension_key = dimensions.dimension_key
        platform = [record["os"], record["arch"],
                    Hardware::CPU::X86_64_LEVELS[record["cpu_family"]&.to_s]].compact.join(" ")
        dimension = case category
        when :homebrew_devcmdrun_developer
          "devcmdrun=#{record["devcmdrun"]} HOMEBREW_DEVELOPER=#{record["developer"]}"
        when :homebrew_os_arch_ci, :homebrew_os_arch_level_ci
          ci_suffix = " (CI)" if record["ci"] == "true"
          "#{platform}#{ci_suffix}"
        when :homebrew_prefixes
          prefix = record["prefix"].to_s
          standard = STANDARD_PREFIXES.any? { |std| std.casecmp?(prefix) }
          standard ? prefix : "custom-prefix (#{platform})"
        when :os_versions
          format_os_version_dimension(record["os_name_and_version"]&.to_s)
        when :command_run_options
          sorted_options = record["options"].to_s.split.sort.join(" ")
          "#{record["command"]} #{sorted_options}"
        when :test_bot_test
          test_bot_dimension(record["command"].to_s, os: record["os"].to_s, arch: record["arch"].to_s,
                                                passed: record["passed"] == "true")
        else
          record[dimensions.groups.first.to_s]&.to_s
        end
        return if dimension.blank?

        if dimension_key.is_a?(Symbol) && (core_tap_name = CORE_TAP_NAMES[dimension_key])
          dimension = [record["tap_name"].presence, dimension].compact.join("/")
          seen = Set.new
          while (new_name = package_renames[dimension]) && seen.add?(dimension)
            dimension = new_name
          end

          return if all_core_formulae_json && !dimension.start_with?("#{core_tap_name}/")

          dimension = dimension.delete_prefix("#{core_tap_name}/")
        end

        if (all_core_formulae_json || category == :build_error) &&
           (options = record["options"]&.to_s.presence)
          # homebrew/core formulae don't have non-HEAD options but they ended up in our analytics anyway.
          options = options.split.include?("--HEAD") ? "--HEAD" : "" if all_core_formulae_json
          dimension = "#{dimension} #{options}"
        end

        dimension = dimension.strip
        return if dimension.match?(/[<>]/)

        dimension
      end

      sig { params(command: String, os: String, arch: String, passed: T::Boolean).returns(T.nilable(String)) }
      def test_bot_dimension(command, os:, arch:, passed:)
        command_and_package, options = command.split.partition { |arg| !arg.start_with?("-") }

        # Cleanup bad data before https://github.com/Homebrew/homebrew-test-bot/pull/1043
        # Can delete this code after 27th April 2025.
        return if %w[audit install linkage style test].exclude?(command_and_package.first)
        return if command_and_package.last.to_s.include?("/")
        return if options.intersect?(%w[--tap= --only-dependencies --cached])

        command_line = (command_and_package + options.sort).join(" ")
        result = passed ? "PASSED" : "FAILED"
        "#{command_line} (#{os} #{arch}) (#{result})"
      end

      sig { params(dimension_key: T.any(String, Symbol)).returns(T::Hash[String, String]) }
      def package_renames(dimension_key)
        return {} unless [:formula, :cask].include?(dimension_key)

        require "tap"

        package_renames = {}
        casks = dimension_key == :cask
        Tap.all.select(&:official?).each do |tap|
          (casks ? tap.cask_renames : tap.formula_renames).each do |old_name, new_name|
            package_renames["#{tap.name}/#{old_name}"] = "#{tap.name}/#{new_name}"
          end
          tap.tap_migrations.each do |old_name, new_name|
            package_renames["#{tap.name}/#{old_name}"] = if Utils.full_name?(new_name)
              new_name
            else
              "#{new_name}/#{old_name}"
            end
          end
        end
        package_renames
      end
    end
  end
end
