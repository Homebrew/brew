# typed: strict
# frozen_string_literal: true

require "system_command"

module Utils
  module Analytics
    # Query and format the analytics stored in InfluxDB.
    class Influx
      include Utils::Output::Mixin

      FIRST_INFLUXDB_ANALYTICS_DATE = Date.new(2023, 03, 27).freeze
      CORE_TAP_NAMES = T.let({ formula: "homebrew/core", cask: "homebrew/cask" }.freeze, T::Hash[Symbol, String])
      STANDARD_PREFIXES = %w[/opt/homebrew /usr/local /home/linuxbrew/.linuxbrew].freeze

      ENV_CONFIG_COUNT_KEYS = T.let({
        "non_default" => :non_default_count,
        "default"     => :set_default_count,
        "unset"       => :unset_count,
      }.freeze, T::Hash[String, Symbol])
      private_constant :ENV_CONFIG_COUNT_KEYS

      class CategoryDimensions < T::Struct
        const :bucket, Symbol
        const :dimension_key, T.any(String, Symbol)
        const :groups, T::Array[Symbol]
        const :where, String, default: ""
      end

      DEFAULT_CATEGORY_DIMENSIONS = CategoryDimensions.new(
        bucket: :formula_install, dimension_key: :formula, groups: [:package, :tap_name, :options],
      ).freeze
      category_dimensions = {
        homebrew_devcmdrun_developer: CategoryDimensions.new(
          bucket: :formula_install, dimension_key: "devcmdrun_developer", groups: [:devcmdrun, :developer],
        ),
        homebrew_env_config:          CategoryDimensions.new(
          bucket: :command_run, dimension_key: "env_config", groups: [:env_config, :env_config_state],
          # Events predating the user-set-aware `env_config_state` tag
          # counted brew's own exports as configuration, so drop them.
          where:  " AND env_config_state IS NOT NULL"
        ),
        homebrew_os_arch_ci:          CategoryDimensions.new(
          bucket: :formula_install, dimension_key: "os_arch_ci", groups: [:os, :arch, :ci],
        ),
        homebrew_os_arch_level_ci:    CategoryDimensions.new(
          bucket: :formula_install, dimension_key: "os_arch_level_ci", groups: [:os, :arch, :cpu_family, :ci],
          # Events predating the `cpu_family` tag can't be attributed to one.
          where:  " AND cpu_family IS NOT NULL"
        ),
        homebrew_prefixes:            CategoryDimensions.new(
          bucket: :formula_install, dimension_key: "prefix", groups: [:prefix, :os, :arch],
        ),
        homebrew_versions:            CategoryDimensions.new(
          bucket: :formula_install, dimension_key: "version", groups: [:version],
        ),
        os_versions:                  CategoryDimensions.new(
          bucket: :formula_install, dimension_key: :os_version, groups: [:os_name_and_version],
        ),
        command_run:                  CategoryDimensions.new(
          bucket: :command_run, dimension_key: "command_run", groups: [:command],
        ),
        command_run_options:          CategoryDimensions.new(
          bucket:        :command_run,
          dimension_key: "command_run_options",
          groups:        [:command, :options, :devcmdrun, :developer],
        ),
        test_bot_test:                CategoryDimensions.new(
          bucket: :test_bot_test, dimension_key: "test_bot_test", groups: [:command, :passed, :arch, :os],
        ),
        cask_install:                 CategoryDimensions.new(
          bucket: :cask_install, dimension_key: :cask, groups: [:package, :tap_name],
        ),
        build_error:                  CategoryDimensions.new(
          bucket: :build_error, dimension_key: :formula, groups: [:package, :tap_name, :options],
        ),
      }
      CATEGORY_DIMENSIONS = T.let(category_dimensions.freeze, T::Hash[Symbol, CategoryDimensions])

      sig { void }
      def setup_python
        uv = which("uv", ORIGINAL_PATHS)
        odie <<~EOS if uv.nil?
          `uv` is required. Try:
            brew install uv
        EOS

        vendor_python = venv_root.dirname
        vendor_python.children.reject { |path| path == venv_root }.each(&:rmtree) if vendor_python.exist?

        with_env(UV_PROJECT_ENVIRONMENT: venv_root.to_s) do
          SystemCommand.safe_system uv, "sync", "--frozen", "--project", formula_analytics_root, out: :err
        end
      end

      sig { returns(Pathname) }
      def formula_analytics_root
        HOMEBREW_LIBRARY/"Homebrew/formula-analytics"
      end

      sig { returns(Pathname) }
      def influxdb_query_script
        formula_analytics_root/"influxdb-query.py"
      end

      sig { returns(Pathname) }
      def venv_root
        python_version = (formula_analytics_root/".python-version").read.chomp
        Pathname.new("~/.brew-formula-analytics/vendor/python").expand_path/python_version
      end

      sig { returns(Pathname) }
      def venv_python
        venv_root/"bin/python"
      end

      sig {
        params(categories: T::Array[Symbol], days_ago: Integer,
               all_core_formulae_json: T::Boolean).returns(T::Array[T::Hash[Symbol, T.untyped]])
      }
      def query(categories:, days_ago: 30, all_core_formulae_json: false)
        odie "`$HOMEBREW_NO_ANALYTICS` is set!" if ENV["HOMEBREW_NO_ANALYTICS"]

        odie "No InfluxDB credentials found in `$HOMEBREW_INFLUXDB_TOKEN`!" unless ENV["HOMEBREW_INFLUXDB_TOKEN"]

        max_days_ago = (Date.today - FIRST_INFLUXDB_ANALYTICS_DATE).to_s.to_i
        if days_ago > max_days_ago
          opoo "Analytics started #{FIRST_INFLUXDB_ANALYTICS_DATE}. `--days-ago` set to maximum value."
          days_ago = max_days_ago
        end
        if days_ago > 365
          opoo "Analytics are only retained for 1 year, setting `--days-ago=365`."
          days_ago = 365
        end

        categories.map do |category|
          query_category(category, days_ago:, all_core_formulae_json:)
        end
      end

      sig { params(query: String, _block: T.proc.params(record: T::Hash[String, T.untyped]).void).void }
      def each_influx_record(query, &_block)
        require "json"
        require "tempfile"
        require "uri"
        require "utils/analytics"
        require "utils/popen"

        request = {
          host:     URI.parse(Utils::Analytics.influx_host).host,
          database: Utils::Analytics::INFLUX_BUCKET,
          query:,
        }.to_json

        Tempfile.create("influxdb-query-stderr") do |stderr_file|
          Utils.popen([venv_python.to_s, influxdb_query_script.to_s], "r+b", { err: stderr_file.path }) do |pipe|
            pipe.write request
            pipe.close_write
            pipe.each_line { |line| yield JSON.parse(line) }
          end

          next if $CHILD_STATUS.success?

          stderr = stderr_file.read
          if stderr.include?("unauthenticated")
            odie "Could not authenticate with InfluxDB! Please check your `$HOMEBREW_INFLUXDB_TOKEN`!"
          end
          odie "InfluxDB query failed:\n#{stderr}"
        end
      end

      sig {
        params(category: Symbol, days_ago: Integer, all_core_formulae_json: T::Boolean)
          .returns(T::Hash[Symbol, T.anything])
      }
      def query_category(category, days_ago:, all_core_formulae_json:)
        require "hardware"
        require "utils/analytics"
        require "json"

        env_config = category == :homebrew_env_config
        dimensions = CATEGORY_DIMENSIONS.fetch(category, DEFAULT_CATEGORY_DIMENSIONS)
        dimension_key = dimensions.dimension_key
        package_renames = self.package_renames(dimension_key)
        query = category_query(category, dimensions, days_ago:, all_core_formulae_json:)

        count_keys = [:count]
        count_keys.concat(ENV_CONFIG_COUNT_KEYS.values) if env_config
        empty_counts = count_keys.to_h { |key| [key, 0] }
        items_by_dimension = {}
        total_count = 0
        each_influx_record(query) do |record|
          dimension = record_dimension(record, category, dimensions, package_renames:, all_core_formulae_json:)
          next unless dimension

          count = record["count"]
          total_count += count
          item = items_by_dimension[dimension] ||= { number: nil, dimension_key => dimension, **empty_counts }
          item[:count] += count
          next unless env_config

          item[ENV_CONFIG_COUNT_KEYS.fetch(record["env_config_state"])] += count
        end

        # Released clients don't send `cpu_family` yet, so allow an empty report.
        odie "No data returned" if total_count.zero? && category != :homebrew_os_arch_level_ci

        json = {
          category:,
          total_items: items_by_dimension.length,
          start_date: Date.today - days_ago,
          end_date: Date.today,
          total_count:,
        }

        return json.merge(formulae: core_formula_counts(items_by_dimension)) if all_core_formulae_json

        items = items_by_dimension.values
        items.each do |item|
          if env_config
            item[:percent] = item[:non_default_count].to_f / item[:count]
            next
          end

          item[:percent] = item[:count].to_f / total_count
        end

        sort_key = env_config ? :percent : :count
        json[:items] = items
        items.sort_by! { |item| -item[sort_key] }.each_with_index do |item, index|
          item[:number] = index + 1
          item[:percent] = Utils::Analytics.format_percent(item[:percent] * 100).delete_suffix(".00")
          count_keys.each { |key| item[key] = Utils::Analytics.format_count(item[key]) }
          next unless env_config

          item[:default_value] = Homebrew::EnvConfig.default_description(item[dimension_key].to_sym)
        end

        json
      end

      sig {
        params(record: T::Hash[String, T.nilable(T.any(Integer, String))], category: Symbol,
               dimensions: CategoryDimensions, package_renames: T::Hash[String, String], all_core_formulae_json: T::Boolean)
          .returns(T.nilable(String))
      }
      def record_dimension(record, category, dimensions, package_renames:, all_core_formulae_json: false)
        if category == :homebrew_env_config
          return env_config_dimension(record["env_config"].to_s, record["env_config_state"])
        end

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
          record[dimensions.groups.first.to_s].to_s
        end
        return if dimension.blank?

        package_dimension(dimension, record, category, dimension_key, package_renames, all_core_formulae_json:)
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

      sig { params(dimension: T.nilable(String)).returns(T.nilable(String)) }
      def format_os_version_dimension(dimension)
        return if dimension.blank?

        require "macos_version"
        require "utils/analytics"

        wsl = dimension.end_with?(Utils::Analytics::WSL_SUFFIX)
        dimension = dimension.delete_suffix(Utils::Analytics::WSL_SUFFIX)
        dimension = dimension.gsub(/^Intel ?/, "")
                             .gsub(/^macOS ?/, "")
                             .gsub(/ \(.+\)$/, "")

        begin
          macos_version = ::MacOSVersion.new(dimension)
          release_version = macos_version.release_version
          os_name = if macos_version < "10.12"
            "OS X"
          else
            "macOS"
          end
          if (release_name = macos_version.release_name)
            return "#{os_name} #{release_name} (#{release_version})"
          end

          return "#{os_name} #{release_version}"
        rescue MacOSVersion::Error
          nil
        end

        formatted_dimension = case dimension
        when /Ubuntu(-Server)? (14|16|18|20|22|24)\.04/ then "Ubuntu #{Regexp.last_match(2)}.04 LTS"
        when /Ubuntu(-Server)? (\d+\.\d+).\d ?(LTS)?/
          "Ubuntu #{Regexp.last_match(2)} #{Regexp.last_match(3)}".strip
        when %r{Debian GNU/Linux (\d+)} then "Debian #{Regexp.last_match(1)}"
        when /CentOS (\w+) (\d+)/ then "CentOS #{Regexp.last_match(1)} #{Regexp.last_match(2)}"
        when /Fedora Linux (\d+)[.\d]*/ then "Fedora Linux #{Regexp.last_match(1)}"
        when /KDE neon .*?([\d.]+)/ then "KDE neon #{Regexp.last_match(1)}"
        when /Amazon Linux (\d+)\.[.\d]*/ then "Amazon Linux #{Regexp.last_match(1)}"
        when /^Armbian\S*(?: OS)? (\d+)\.0?(\d+)\S*(?: (\w+))?/
          release_name = Regexp.last_match(3)&.downcase
          "Armbian #{Regexp.last_match(1)}.#{Regexp.last_match(2)} #{release_name}".strip
        when /Fedora Linux Rawhide[.\dn]*/ then "Fedora Linux Rawhide"
        when /Red Hat Enterprise Linux CoreOS (\d+\.\d+)[-.\d]*/
          "Red Hat Enterprise Linux CoreOS #{Regexp.last_match(1)}"
        when /([A-Za-z ]+)\s+(\d+)\.\d{8}[.\d]*/ then "#{Regexp.last_match(1)} #{Regexp.last_match(2)}"
        else dimension
        end

        Utils::Analytics.with_wsl_suffix_if_needed(formatted_dimension, wsl:)
      end

      private

      sig {
        params(items_by_dimension: T::Hash[String, T::Hash[Symbol, T.untyped]])
          .returns(T::Hash[String, T::Array[T::Hash[Symbol, T.untyped]]])
      }
      def core_formula_counts(items_by_dimension)
        formulae = {}
        items_by_dimension.each do |dimension, item|
          name = dimension.split.fetch(0)
          next if name.include?("/")

          (formulae[name] ||= []) << item
        end
        formulae.each_value do |items|
          items.sort_by! { |item| -item[:count] }.each do |item|
            item.delete(:number)
            item[:count] = Utils::Analytics.format_count(item[:count])
          end
        end
        formulae.sort.to_h
      end

      sig {
        params(dimension: String, record: T::Hash[String, T.nilable(T.any(Integer, String))], category: Symbol,
               dimension_key: T.any(String, Symbol), package_renames: T::Hash[String, String],
               all_core_formulae_json: T::Boolean)
          .returns(T.nilable(String))
      }
      def package_dimension(dimension, record, category, dimension_key, package_renames, all_core_formulae_json:)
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
           (options = record["options"].to_s.presence)
          # homebrew/core formulae don't have non-HEAD options but they ended up in our analytics anyway.
          options = options.split.include?("--HEAD") ? "--HEAD" : "" if all_core_formulae_json
          dimension = "#{dimension} #{options}"
        end

        dimension = dimension.strip
        return if dimension.match?(/[<>]/)

        dimension
      end

      sig { params(name: String, state: T.nilable(T.any(Integer, String))).returns(T.nilable(String)) }
      def env_config_dimension(name, state)
        # Drop malformed events from non-standard clients and events
        # for variables Homebrew no longer supports.
        return unless state.is_a?(String)
        return unless ENV_CONFIG_COUNT_KEYS.key?(state)
        return unless Homebrew::EnvConfig::ENVS.key?(name.to_sym)

        name
      end

      sig { params(category: Symbol, dimensions: CategoryDimensions, days_ago: Integer, all_core_formulae_json: T::Boolean).returns(String) }
      def category_query(category, dimensions, days_ago:, all_core_formulae_json:)
        additional_where = all_core_formulae_json ? " AND tap_name ~ '^homebrew/'" : ""
        additional_where += dimensions.where if dimensions.where.present?
        additional_where += " AND on_request = 'true'" if category == :formula_install_on_request

        count = if dimensions.bucket == :command_run
          # Anyone can send events so only trust the sample rate `brew` uses.
          sample_rate = Utils::Analytics::COMMAND_SAMPLE_RATE
          "SUM(CASE WHEN \"sample_rate\" = '#{sample_rate}' THEN #{sample_rate} ELSE 1 END)"
        else
          "COUNT(*)"
        end

        sql_groups = dimensions.groups.map { |e| "\"#{e}\"" }.join(",")
        <<~EOS
          SELECT #{sql_groups}, #{count} AS "count" FROM "#{dimensions.bucket}" WHERE time >= now() - INTERVAL '#{days_ago} day'#{additional_where} GROUP BY #{sql_groups}
        EOS
      end
    end
  end
end
