# typed: strict
# frozen_string_literal: true

module Utils
  module Analytics
    class Influx
      sig { params(query: String, _block: T.proc.params(record: T::Hash[String, T.untyped]).void).void }
      def each_influx_record(query, &_block)
        require "json"
        require "tempfile"
        require "utils/analytics"
        require "utils/popen"

        request = {
          host:     URI.parse(Utils::Analytics.influx_host).host,
          org:      Utils::Analytics::INFLUX_ORG,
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
        additional_where = all_core_formulae_json ? " AND tap_name ~ '^homebrew/'" : ""
        dimensions = CATEGORY_DIMENSIONS.fetch(category, DEFAULT_CATEGORY_DIMENSIONS)
        dimension_key = dimensions.dimension_key
        additional_where += dimensions.where if dimensions.where.present?
        additional_where += " AND on_request = 'true'" if category == :formula_install_on_request

        package_renames = self.package_renames(dimension_key)

        sql_groups = dimensions.groups.map { |e| "\"#{e}\"" }.join(",")
        query = <<~EOS
          SELECT #{sql_groups}, COUNT(*) AS "count" FROM "#{dimensions.bucket}" WHERE time >= now() - INTERVAL '#{days_ago} day'#{additional_where} GROUP BY #{sql_groups}
        EOS

        json = {
          category:,
          total_items: 0,
          start_date:  Date.today - days_ago.to_i,
          end_date:    Date.today,
          total_count: 0,
          items:       [],
        }

        each_influx_record(query) do |record|
          count = record["count"]
          if env_config
            state = record["env_config_state"]
            env_config_name = record["env_config"].to_s
            # Drop malformed events from non-standard clients and events
            # for variables Homebrew no longer supports.
            next if %w[unset default non_default].exclude?(state)
            next unless Homebrew::EnvConfig::ENVS.key?(env_config_name.to_sym)

            state_counts = { state => count }
            json[:total_count] += count
            json[:items] << {
              number: nil,
              dimension_key => env_config_name,
              count:,
              non_default_count: state_counts.fetch("non_default", 0),
              set_default_count: state_counts.fetch("default", 0),
              unset_count:       state_counts.fetch("unset", 0),
            }
            next
          end

          dimension = record_dimension(record, category, dimensions, package_renames:, all_core_formulae_json:)
          next unless dimension

          json[:total_count] += count

          json[:items] << { number: nil, dimension_key => dimension, count: }
        end

        # Released clients don't send `cpu_family` yet, so allow an empty report.
        odie "No data returned" if json[:total_count].zero? && category != :homebrew_os_arch_level_ci

        # Combine identical values
        count_keys = [:count]
        count_keys += [:non_default_count, :set_default_count, :unset_count] if env_config
        json[:items] = json[:items].group_by { |item| item[dimension_key] }.map do |_, items|
          items.fetch(0).merge(count_keys.to_h { |key| [key, items.sum { |item| item[key] }] })
        end
        json[:total_items] = json[:items].length

        if all_core_formulae_json
          json[:formulae] = json.delete(:items).group_by { |item| item[dimension_key].split.first }.sort.to_h
          json[:formulae].reject! { |name, _| name.include?("/") }
          json[:formulae].each_value do |items|
            items.sort_by! { |item| -item[:count] }.each do |item|
              item.delete(:number)
              item[:count] = Utils::Analytics.format_count(item[:count])
            end
          end
        else
          json[:items].each do |item|
            count = env_config ? item[:non_default_count] : item[:count]
            total = env_config ? item[:count] : json[:total_count]
            item[:percent] = count.to_f / total
          end

          sort_key = env_config ? :percent : :count
          json[:items].sort_by! { |item| -item[sort_key] }.each_with_index do |item, index|
            item[:number] = index + 1
            item[:percent] = Utils::Analytics.format_percent(item[:percent] * 100).delete_suffix(".00")
            count_keys.each { |key| item[key] = Utils::Analytics.format_count(item[key]) }
            next unless env_config

            item[:default_value] = Homebrew::EnvConfig.default_description(item[dimension_key].to_sym)
          end
        end

        json
      end
    end
  end
end
