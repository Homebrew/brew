# typed: strict
# frozen_string_literal: true

require "api/analytics"
require "api/env"
require "simulate_system"
require "utils/output"

require "api/fetch"
require "api/index_files"
require "api/jws"
require "api/names"
require "api/payload_cache"

# Runtime signature checks happen before lazy method-body requires run.
require "download_queue" if ENV["HOMEBREW_SORBET_RUNTIME"]

module Homebrew
  # Helper functions for using Homebrew's formulae.brew.sh API.
  module API
    DownloadQueueType = T.type_alias { T.nilable(Homebrew::DownloadQueue) }

    autoload :Cask, "api/cask"
    autoload :CaskStruct, "api/cask_struct"
    autoload :Formula, "api/formula"
    autoload :FormulaStruct, "api/formula_struct"

    require "api/internal"
    require "api/packages_index"

    extend Utils::Output::Mixin

    HOMEBREW_CACHE_API = T.let((HOMEBREW_CACHE/"api").freeze, Pathname)
    HOMEBREW_CACHE_API_SOURCE = T.let((HOMEBREW_CACHE/"api-source").freeze, Pathname)
    DEFAULT_API_STALE_SECONDS = 604_800 # 7 days
    # Revalidate unsigned per-resource responses hourly to limit how long a
    # poisoned cache can persist without requiring a request for every command.
    UNSIGNED_API_STALE_SECONDS = T.let(60 * 60, Integer)

    sig { params(target: Pathname, stale_seconds: T.nilable(Integer)).returns(T::Boolean) }
    def self.skip_download?(target:, stale_seconds:)
      return true if Homebrew.running_as_root_but_not_owned_by_root?
      return false if !target.exist? || target.empty?
      return true unless stale_seconds

      (Time.now - stale_seconds) < target.mtime
    end

    sig {
      params(json:       T::Hash[String, T.untyped],
             bottle_tag: T.nilable(::Utils::Bottles::Tag)).returns(T::Hash[String, T.untyped])
    }
    def self.merge_variations(json, bottle_tag: nil)
      return json unless json.key?("variations")

      bottle_tag ||= Homebrew::SimulateSystem.current_tag

      if (variation = json.dig("variations", bottle_tag.to_s).presence) ||
         (variation = json.dig("variations", bottle_tag.to_sym).presence)
        json = json.merge(variation)
      end

      json.except("variations")
    end

    sig { void }
    def self.fetch_api_files!
      stale_seconds = if ENV["HOMEBREW_API_UPDATED"].present? ||
                         (Homebrew::EnvConfig.no_auto_update? && !Homebrew::EnvConfig.force_api_auto_update?)
        nil
      elsif Homebrew.auto_update_command?
        Homebrew::EnvConfig.api_auto_update_secs.to_i
      else
        DEFAULT_API_STALE_SECONDS
      end

      # The internal API is now always used; read this only to surface its deprecation.
      Homebrew::EnvConfig.use_internal_api?
      target = Internal.cached_packages_json_file_path
      if target.exist? && !target.empty? && skip_download?(target:, stale_seconds:)
        ENV["HOMEBREW_API_UPDATED"] = "1"
        return
      end

      require "download_queue"
      download_queue = Homebrew::DownloadQueue.new(quiet: Context.current.quiet?)
      Homebrew::API::Internal.fetch_packages_api!(download_queue:, stale_seconds:, enqueue: true)

      ENV["HOMEBREW_API_UPDATED"] = "1"

      begin
        download_queue.fetch(heading: "Downloading Homebrew API data")
      ensure
        download_queue.shutdown
      end
    end

    # Compare publication and refresh times on the same cached envelope, even when offline.
    sig { returns(T.nilable(Integer)) }
    def self.cached_packages_delay_hours
      Internal.cached_packages_json_file_path.open("rb") do |file|
        refreshed_at = file.stat.mtime.to_i
        envelope = JSON.parse(file.read)
        next unless envelope.is_a?(Hash)

        verified, data = verify_and_parse_jws(envelope)
        next if !verified || !data.is_a?(Hash)

        metadata = data["metadata"]
        generated_at = metadata["generated_at"] if metadata.is_a?(Hash)
        (refreshed_at - generated_at) / 3600 if generated_at.is_a?(Integer)
      end
    rescue SystemCallError, JSON::ParserError, ArgumentError
      nil
    end
  end
end
