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
    end

    require_relative "influx/query"
    require_relative "influx/dimensions"
    require_relative "influx/os_versions"
  end
end
