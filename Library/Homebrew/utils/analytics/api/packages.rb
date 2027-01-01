# typed: strict
# frozen_string_literal: true

module Utils
  module Analytics
    class API
      sig { void }
      def generate_influx
        influx = Utils::Analytics::Influx.new
        influx.setup_python
        SystemCommand.safe_system influx.venv_python, influx.influxdb_query_script, "--check"

        CATEGORIES.map { |category| category.delete_prefix("core-") }.uniq.each do |category|
          FileUtils.rm_rf ["_data/analytics/#{category}", "api/analytics/#{category}"]
        end

        CATEGORIES.each do |category|
          category_name = category.delete_prefix("core-")
          all_core = category != category_name
          if all_core
            cask_install = category_name == "cask-install"
            data_source = cask_install ? "homebrew-cask" : "homebrew-core"
          end
          measurement = MEASUREMENTS.fetch(category_name) { category_name.tr("-", "_").to_sym }
          DAYS.each do |days|
            next if days != "30" && category_name == "build-error" && all_core

            puts "Querying #{category} analytics over #{days} days"
            retries = 0
            begin
              data = influx.query(categories: [measurement], days_ago: days.to_i,
                                  all_core_formulae_json: all_core).fetch(0)
            rescue SystemExit
              raise if retries >= MAX_RETRIES

              sleep 4**(retries + 2)
              retries += 1
              puts "Retrying #{category} (#{retries}/#{MAX_RETRIES})..."
              retry
            end
            Utils::Analytics.write_api(category_name, "#{days}d", data, data_source:)
          end
        end
      end

      sig { void }
      def generate_github_packages
        analytics = JSON.parse(Pathname("_data/analytics/install/homebrew-core/30d.json").read)
        names = if CoreTap.instance.installed?
          Homebrew::API.with_no_api_env { CoreTap.instance.formula_names }
        else
          Homebrew::API::Formula.all_formulae.keys
        end
        counts = names.to_h do |name|
          [name, analytics.fetch("formulae").fetch(name, []).sum { |item| item.fetch("count").delete(",").to_i }]
        end
        names = download_formula_names(counts, limit: @github_packages_limit)
        pending = Queue.new
        results = Queue.new
        names.each { |name| pending << name }
        Array.new(4) do
          Thread.new do
            loop do
              name = begin
                pending.pop(true)
              rescue ThreadError
                break
              end
              downloads = GitHubPackages.downloads(name)
              unless downloads
                results << [name, nil]
                next
              end

              count = counts.fetch(name)
              results << [name, downloads.serialize.merge(
                "analytics_30d"        => count,
                "analytics_start_date" => analytics.fetch("start_date"),
                "analytics_end_date"   => analytics.fetch("end_date"),
                "analytics_ratio"      => ((downloads.last_30_days.to_f / count).round(2) if count.positive?),
              )]
            end
          end
        end.each(&:join)

        write_github_packages(names, counts, results)
      end

      sig { params(counts: T::Hash[String, Integer], limit: Integer).returns(T::Array[String]) }
      def download_formula_names(counts, limit:)
        counts.keys.sort_by { |name| [-counts.fetch(name), name] }.first(limit)
      end

      private

      sig { params(names: T::Array[String], counts: T::Hash[String, Integer], results: Thread::Queue).void }
      def write_github_packages(names, counts, results)
        formulae = Array.new(results.size) { results.pop }.to_h
        data = {
          catalog_formulae:           counts.length,
          selected_formulae:          names.length,
          analytics_coverage_percent: if counts.values.sum.positive?
                                        (100.0 * names.sum { |name| counts.fetch(name) } / counts.values.sum).round(2)
          end,
          unavailable_formulae:       names.select { |name| formulae[name].nil? }.sort,
          formulae:                   formulae.compact.sort.to_h,
          totals:                     {
            all_time:        formulae.compact.values.sum { |row| row.fetch("all_time") },
            last_30_days:    formulae.compact.values.sum { |row| row.fetch("last_30_days") },
            analytics_30d:   formulae.compact.values.sum { |row| row.fetch("analytics_30d") },
            analytics_ratio: if (ratios = formulae.compact.values.filter_map { |row| row["analytics_ratio"] }).any?
                               (ratios.sum / ratios.size).round(2)
            end,
          },
        }
        Utils::Analytics.write_api("github-packages", "30d", data)
      end
    end
  end
end
