# typed: strict
# frozen_string_literal: true

module Homebrew
  module API
    module Internal
      sig { returns(T::Hash[Utils::Bottles::Tag, Utils::Bottles::Tag]) }
      private_class_method def self.effective_tags
        @effective_tags ||= T.let({}, T.nilable(T::Hash[Utils::Bottles::Tag, Utils::Bottles::Tag]))
      end

      sig { returns(Utils::Bottles::Tag) }
      private_class_method def self.effective_tag
        current_tag = SimulateSystem.current_tag
        effective_tags[current_tag] ||= current_tag
      end

      sig { returns(Utils::Bottles::Tag) }
      private_class_method def self.fallback_tag
        effective_tag
      end

      sig { returns(String) }
      private_class_method def self.packages_endpoint
        "internal/packages.#{effective_tag}.jws.json"
      end

      sig { returns(Pathname) }
      def self.cached_packages_json_file_path
        HOMEBREW_CACHE_API/packages_endpoint
      end

      sig {
        params(download_queue: DownloadQueueType, stale_seconds: T.nilable(Integer), enqueue: T::Boolean)
          .returns([T.any(T::Hash[String, T.untyped], Homebrew::API::PackagesIndex), T::Boolean])
      }
      def self.fetch_packages_api!(download_queue: nil, stale_seconds: nil, enqueue: false)
        old_failed = Homebrew.failed?
        json_contents, updated = begin
          cached_packages_index(stale_seconds:, enqueue:) ||
            Homebrew::API.fetch_json_api_file(packages_endpoint, stale_seconds:, download_queue:, enqueue:)
        rescue ErrorDuringExecution => e
          raise if e.stderr.exclude?("HTTP status: 404") || effective_tag == fallback_tag

          effective_tags[SimulateSystem.current_tag] = fallback_tag
          Homebrew.failed = old_failed
          retry
        end

        [T.cast(json_contents, T.any(T::Hash[String, T.untyped], Homebrew::API::PackagesIndex)), updated]
      end

      # Serves a fresh cached packages payload through its byte-offset index
      # so only the entries that get used are parsed, building the index
      # after a full parse when it is missing or stale.
      sig {
        params(stale_seconds: T.nilable(Integer), enqueue: T::Boolean)
          .returns(T.nilable([T.any(T::Hash[String, T.untyped], Homebrew::API::PackagesIndex), T::Boolean]))
      }
      private_class_method def self.cached_packages_index(stale_seconds:, enqueue:)
        return if enqueue

        cached = Homebrew::API.cached_internal_packages_payload(packages_endpoint, stale_seconds:)
        return if cached.nil?

        payload, source_stat = cached
        target = cached_packages_json_file_path
        index = Homebrew::API::PackagesIndex.load(target, payload:, source_stat:)
        return [index, false] if index

        parsed = JSON.parse(payload, freeze: true)
        return unless parsed.is_a?(Hash)

        Homebrew::API::PackagesIndex.write!(target, payload:, parsed:, source_stat:)
        [parsed, false]
      end

      sig { returns(T::Boolean) }
      def self.download_and_cache_data!
        json_contents, updated = fetch_packages_api!
        packages_cache.formula_structs = {}
        packages_cache.cask_structs = {}
        if json_contents.is_a?(Homebrew::API::PackagesIndex)
          packages_cache.packages_index = json_contents
        else
          cache_parsed_packages!(json_contents)
        end

        updated
      end
      private_class_method :download_and_cache_data!
    end
  end
end
