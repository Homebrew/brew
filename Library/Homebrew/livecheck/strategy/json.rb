# typed: strict
# frozen_string_literal: true

require "livecheck/strategic"

module Homebrew
  module Livecheck
    module Strategy
      # The {Json} strategy fetches content at a URL, parses it as JSON and
      # provides the parsed data to a `strategy` block. If a regex is present
      # in the `livecheck` block, it should be passed as the second argument to
      # the `strategy` block.
      #
      # This is a generic strategy that doesn't contain any logic for finding
      # versions, as the structure of JSON data varies. Instead, a `strategy`
      # block must be used to extract version information from the JSON data.
      #
      # This strategy is not applied automatically and it is necessary to use
      # `strategy :json` in a `livecheck` block (in conjunction with a
      # `strategy` block) to use it.
      #
      # This strategy's {find_versions} method can be used in other strategies
      # that work with JSON content, so it should only be necessary to write
      # the version-finding logic that works with the parsed JSON data.
      #
      # @api public
      class Json
        extend Strategic

        # A priority of zero causes livecheck to skip the strategy. We do this
        # for {Json} so we can selectively apply it only when a strategy block
        # is provided in a `livecheck` block.
        PRIORITY = 0

        # The `Regexp` used to determine if the strategy applies to the URL.
        URL_MATCH_REGEX = %r{^https?://}i

        # Whether the strategy can be applied to the provided URL.
        # {Json} will technically match any HTTP URL but is only usable with
        # a `livecheck` block containing a `strategy` block.
        #
        # @param url [String] the URL to match against
        # @return [Boolean]
        sig { override.params(url: String).returns(T::Boolean) }
        def self.match?(url)
          URL_MATCH_REGEX.match?(url)
        end

        # Parses JSON text and returns the parsed data.
        # @param content [String] the JSON text to parse
        sig { params(content: String).returns(T.untyped) }
        def self.parse_json(content)
          require "json"

          begin
            JSON.parse(content, allow_duplicate_key: true)
          rescue JSON::ParserError
            raise "Content could not be parsed as JSON."
          end
        end

        # Identifies versions in JSON data using a `strategy` block.
        # If the block has two parameters, the parsed JSON data will be used as
        # the first argument and the regex (if any) will be the second.
        # Otherwise, only the parsed JSON data will be passed to the block.
        #
        # @param content [String, Hash] JSON text or a parsed release to check
        # @param regex [Regexp, nil] a regex for use in a strategy block
        # @return [Array]
        sig {
          params(
            content: T.any(String, T::Hash[String, T.anything]),
            regex:   T.nilable(Regexp),
            block:   T.nilable(Proc),
          ).returns(T::Array[String])
        }
        def self.versions_from_content(content, regex = nil, &block)
          return [] if content.blank? || !block_given?

          json = content.is_a?(String) ? parse_json(content) : content
          return [] if json.blank?

          block_return_value = if block.arity == 2
            yield(json, regex)
          else
            yield(json)
          end
          Strategy.handle_block_return(block_return_value)
        end

        # Checks the JSON content at the URL for versions, using the provided
        # `strategy` block to extract version information.
        #
        # @param url [String] the URL of the content to check
        # @param regex [Regexp, nil] a regex for matching versions in content
        # @param content [String, nil] content to check instead of fetching
        # @param options [Options] options to modify behavior
        # @return [Hash]
        sig {
          override.params(
            url:     String,
            regex:   T.nilable(Regexp),
            content: T.nilable(String),
            options: Options,
            block:   T.nilable(Proc),
          ).returns(T::Hash[Symbol, T.anything])
        }
        def self.find_versions(url:, regex: nil, content: nil, options: Options.new, &block)
          raise ArgumentError, "#{Utils.demodulize(name)} requires a `strategy` block" unless block_given?

          match_data = { matches: {}, regex:, url: }
          match_data[:cached] = true if content
          return match_data if url.blank?

          unless match_data[:cached]
            match_data.merge!(Strategy.page_content(url, options:))
            content = match_data[:content]
          end
          return match_data if content.blank?

          versions_from_content(content, regex, &block).each do |match_text|
            match_data[:matches][match_text] = Version.new(match_text)
          end

          match_data
        end
      end
    end
  end
end
