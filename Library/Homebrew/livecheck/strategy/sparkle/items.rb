# typed: strict
# frozen_string_literal: true

module Homebrew
  module Livecheck
    module Strategy
      class Sparkle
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

          minimum_system_version_text =
            Xml.element_text(item, "minimumSystemVersion")&.gsub(/\A\D+|\D+\z/, "")
          if minimum_system_version_text.present?
            minimum_system_version = begin
              MacOSVersion.new(minimum_system_version_text)
            rescue MacOSVersion::Error
              nil
            end
          end

          pub_date = Xml.element_text(item, "pubDate")&.then do |date_string|
            Time.parse(date_string)
          rescue ArgumentError
            # Omit unparsable strings (e.g. non-English dates)
            nil
          end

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
