# typed: strict
# frozen_string_literal: true

require "context"
require "erb"
require "settings"
require "cacheable"
require "utils/output"
require "utils/analytics/events"
require "utils/analytics/output"
require "utils/analytics/reporting"
require "utils/analytics/table"

module Utils
  # Helper module for fetching and reporting analytics data.
  module Analytics
    INFLUX_BUCKET = "analytics"
    INFLUX_HOST = "https://analytics.brew.sh"
    WSL_SUFFIX = " [WSL]"
    ENV_CONFIG_COMMANDS = %w[config fetch install reinstall update update-report upgrade].freeze
    # Linux limits a single `curl` argument (the request body) to 128KiB so stay well under it.
    INFLUX_MAX_BATCH_BYTES = 65_536 # 64KiB
    # These commands make up most analytics events so only report one in `COMMAND_SAMPLE_RATE` of their runs.
    SAMPLED_COMMANDS = %w[
      --env --prefix autoremove bundle cleanup config doctor info install leaves link list outdated postinstall
      search services tap tap-info trust uninstall update-report upgrade uses
    ].freeze
    # `Influx` only scales up this rate so needs to handle the old one too if it changes.
    COMMAND_SAMPLE_RATE = 10

    extend Utils::Output::Mixin
    extend T::Generic
    extend Cacheable

    Cache = type_template { { fixed: T::Hash[Symbol, T.untyped] } }

    extend Context

    sig { params(category: String, name: String, data: T.anything, data_source: T.nilable(String)).void }
    def self.write_api(category, name, data, data_source: nil)
      suffix = File.join(category, data_source || "")
      Pathname("_data/analytics/#{suffix}").mkpath
      Pathname("api/analytics/#{suffix}").mkpath
      Pathname("_data/analytics/#{suffix}/#{name}.json").write(JSON.pretty_generate(data))
      data_source_line = data_source ? "#{data_source}: true" : ""
      Pathname("api/analytics/#{suffix}/#{name}.json").write(<<~EOS)
        ---
        layout: analytics_json
        category: #{category}
        #{data_source_line}
        ---
        {{ content }}
      EOS
    end

    sig { returns(T::Boolean) }
    def self.influx_message_displayed?
      config_true?(:influxanalyticsmessage)
    end

    sig { returns(T::Boolean) }
    def self.messages_displayed?
      return false unless config_true?(:analyticsmessage)
      return false unless config_true?(:caskanalyticsmessage)

      influx_message_displayed?
    end

    sig { returns(T::Boolean) }
    def self.disabled?
      return true if Homebrew::EnvConfig.no_analytics?

      config_true?(:analyticsdisabled)
    end

    sig { returns(T::Boolean) }
    def self.not_this_run?
      ENV["HOMEBREW_NO_ANALYTICS_THIS_RUN"].present?
    end

    sig { returns(T::Boolean) }
    def self.no_message_output?
      # Used by Homebrew/install
      ENV["HOMEBREW_NO_ANALYTICS_MESSAGE_OUTPUT"].present?
    end

    sig { void }
    def self.messages_displayed!
      Homebrew::Settings.write :analyticsmessage, true
      Homebrew::Settings.write :caskanalyticsmessage, true
      Homebrew::Settings.write :influxanalyticsmessage, true
    end

    sig { void }
    def self.enable!
      Homebrew::Settings.write :analyticsdisabled, false
      delete_uuid!
      messages_displayed!
    end

    sig { void }
    def self.disable!
      Homebrew::Settings.write :analyticsdisabled, true
      delete_uuid!
    end

    sig { void }
    def self.delete_uuid!
      Homebrew::Settings.delete :analyticsuuid
    end

    sig { params(key: Symbol).returns(T::Boolean) }
    def self.config_true?(key)
      Homebrew::Settings.read(key) == "true"
    end
  end
end
