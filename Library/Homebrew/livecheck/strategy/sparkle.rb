# typed: strict
# frozen_string_literal: true

require "bundle_version"
require "livecheck/strategic"

module Homebrew
  module Livecheck
    module Strategy
      # The {Sparkle} strategy fetches content at a URL and parses it as a
      # Sparkle appcast in XML format.
      #
      # This strategy is not applied automatically and it's necessary to use
      # `strategy :sparkle` in a `livecheck` block to apply it.
      class Sparkle
        extend Strategic

        # A priority of zero causes livecheck to skip the strategy. We do this
        # for {Sparkle} so we can selectively apply it when appropriate.
        PRIORITY = 0

        # The `Regexp` used to determine if the strategy applies to the URL.
        URL_MATCH_REGEX = %r{^https?://}i

        # Common `os` values used in appcasts to refer to macOS.
        APPCAST_MACOS_STRINGS = ["macos", "osx"].freeze

        # Whether the strategy can be applied to the provided URL.
        #
        # @param url [String] the URL to match against
        # @return [Boolean]
        sig { override.params(url: String).returns(T::Boolean) }
        def self.match?(url)
          URL_MATCH_REGEX.match?(url)
        end

        # Uses `#items_from_content` to identify versions from the Sparkle
        # appcast content or, if a block is provided, passes the content to
        # the block to handle matching.
        #
        # @param content [String] the content to check
        # @param regex [Regexp, nil] a regex for use in a strategy block
        # @return [Array]
        sig {
          params(
            content: String,
            regex:   T.nilable(Regexp),
            block:   T.nilable(Proc),
          ).returns(T::Array[String])
        }
        def self.versions_from_content(content, regex = nil, &block)
          items = sort_items(filter_items(items_from_content(content)))
          return [] if items.empty?

          item = items.fetch(0)

          if block
            block_return_value = case block.parameters[0]
            when [:opt, :item], [:req, :item], [:rest], [:req]
              yield(item, *Array(regex))
            when [:opt, :items], [:req, :items]
              yield(items, *Array(regex))
            else
              raise ArgumentError, "First argument of Sparkle `strategy` block must be `item` or `items`"
            end
            return Strategy.handle_block_return(block_return_value)
          end

          version = item.bundle_version&.nice_version
          version.present? ? [version] : []
        end

        # Checks the content at the URL for new versions.
        #
        # @param url [String] the URL of the content to check
        # @param regex [Regexp, nil] a regex for use in a strategy block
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
          if regex.present? && !block_given?
            raise ArgumentError,
                  "#{Utils.demodulize(name)} only supports a regex when using a `strategy` block"
          end

          match_data = { matches: {}, regex:, url: }
          match_data[:cached] = true if content
          return match_data if url.blank?

          unless match_data[:cached]
            match_data.merge!(Strategy.page_content(url, options:))
            content = match_data[:content]
          end
          return match_data if content.blank?

          versions_from_content(content, regex, &block).each do |version_text|
            match_data[:matches][version_text] = Version.new(version_text)
          end

          match_data
        end

        Item = Struct.new(
          # The title of the Sparkle feed item.
          # @api public
          :title,
          # The download link for the item.
          # @api public
          :link,
          # The release channel name.
          # @api public
          :channel,
          # The URL for the release notes.
          # @api public
          :release_notes_link,
          # The publication date of the item.
          # @api public
          :pub_date,
          # The target operating system.
          # @api public
          :os,
          # The download URL for the update.
          # @api public
          :url,
          # @api private
          :bundle_version,
          # The minimum required system version.
          # @api public
          :minimum_system_version,
        ) do
          # The full version string from the bundle.
          #
          # @api public
          sig { returns(T.nilable(String)) }
          def version = bundle_version.version

          # The short version string from the bundle.
          #
          # @api public
          sig { returns(T.nilable(String)) }
          def short_version = bundle_version.short_version

          # The combined version and short version string.
          #
          # @api public
          sig { returns(String) }
          def nice_version = bundle_version.nice_version
        end

        # Identifies version information from a Sparkle appcast.
        #
        # @param content [String] the text of the Sparkle appcast
        # @return [Item, nil]
        sig { params(content: String).returns(T::Array[Item]) }
        def self.items_from_content(content)
          require "rexml/document"
          xml = Xml.parse_xml(content)

          # Remove prefixes, so we can reliably identify elements
          xml.root&.each_recursive { |node| node.prefix = "" }

          xml.get_elements("//rss//channel//item").filter_map do |item|
            parse_item(item)
          end
        end

        sig { params(item: REXML::Element).returns(T.nilable(Item)) }
        def self.parse_item(item)
          enclosure = item.elements["enclosure"]

          if enclosure
            # REXML keys attributes by their prefixed name, so look them up by
            # their local name instead
            attributes = enclosure.attributes.each_attribute.to_h { |attribute| [attribute.name, attribute.value] }
            url = attributes["url"].presence
            short_version = attributes["shortVersionString"].presence
            version = attributes["version"].presence
            os = attributes["os"].presence
          end

          title = Xml.element_text(item, "title")
          link = Xml.element_text(item, "link")
          url ||= link
          channel = Xml.element_text(item, "channel")
          release_notes_link = Xml.element_text(item, "releaseNotesLink")
          short_version ||= Xml.element_text(item, "shortVersionString")
          version ||= Xml.element_text(item, "version")

          minimum_system_version = self.minimum_system_version(item)

          pub_date = publication_date(item)

          if (match = title&.match(/(\d+(?:\.\d+)*)\s*(\([^)]+\))?\Z/))
            short_version ||= match[1]
            version ||= match[2]
          end

          bundle_version = BundleVersion.new(short_version, version) if short_version || version

          data = {
            title:,
            link:,
            channel:,
            release_notes_link:,
            pub_date:,
            os:,
            url:,
            bundle_version:,
            minimum_system_version:,
          }.compact
          return if data.empty?

          # Set a default `pub_date` (for sorting) if one isn't provided
          data[:pub_date] ||= Time.new(0)

          Item.new(**data)
        end
        private_class_method :parse_item

        sig { params(item: REXML::Element).returns(T.nilable(Time)) }
        private_class_method def self.publication_date(item)
          Xml.element_text(item, "pubDate")&.then do |date_string|
            Time.parse(date_string)
          rescue ArgumentError
            # Omit unparsable strings (e.g. non-English dates)
            nil
          end
        end

        sig { params(item: REXML::Element).returns(T.nilable(MacOSVersion)) }
        private_class_method def self.minimum_system_version(item)
          minimum_system_version_text =
            Xml.element_text(item, "minimumSystemVersion")&.gsub(/\A\D+|\D+\z/, "")
          return if minimum_system_version_text.blank?

          begin
            MacOSVersion.new(minimum_system_version_text)
          rescue MacOSVersion::Error
            nil
          end
        end

        # Filters out items that aren't suitable for Homebrew.
        #
        # @param items [Array] appcast items
        # @return [Array]
        sig { params(items: T::Array[Item]).returns(T::Array[Item]) }
        def self.filter_items(items)
          items.select do |item|
            # Omit items with an explicit `os` value that isn't macOS
            next false if item.os && APPCAST_MACOS_STRINGS.none?(item.os)

            # Omit items for prerelease macOS versions
            if (minimum_system_version = item.minimum_system_version) &&
               minimum_system_version.strip_patch.prerelease?
              next false
            end

            true
          end.compact
        end

        # Sorts items from newest to oldest.
        #
        # @param items [Array] appcast items
        # @return [Array]
        sig { params(items: T::Array[Item]).returns(T::Array[Item]) }
        def self.sort_items(items)
          items.sort_by { |item| [item.pub_date, item.bundle_version] }
               .reverse
        end
      end
    end
  end
end
