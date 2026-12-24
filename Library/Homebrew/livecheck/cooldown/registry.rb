# typed: strict
# frozen_string_literal: true

require "semver"
require "utils/curl"

module Homebrew
  module Livecheck
    module Cooldown
      private

      sig { params(strategy: T.nilable(String), left: String, right: String).returns(T.nilable(Integer)) }
      def compare_versions_for_strategy(strategy, left, right)
        return Semver.compare(left, right) if strategy == "Npm"

        Version.new(left) <=> Version.new(right)
      end

      sig { params(strategy: T.nilable(String), version: String, minimum: String).returns(T::Boolean) }
      def version_at_least?(strategy, version, minimum)
        comparison = compare_versions_for_strategy(strategy, version, minimum)
        !comparison.nil? && !comparison.negative?
      end

      # Returns release metadata already fetched by livecheck or fetches it.
      sig { params(url: T.nilable(String), content: T.nilable(String)).returns(T.nilable(String)) }
      def cooldown_content(url, content = nil)
        return content if content
        return unless url

        stdout, _stderr, status = Utils::Curl.curl_output(
          *Utils::Curl.curl_fail_with_body_args, "--compressed", "--location", "--max-redirs", "5", "--silent", url,
          connect_timeout: 15, max_time: 55, timeout: 60, retries: 0
        ).to_a
        stdout.scrub if status.success?
      end
    end
  end
end
