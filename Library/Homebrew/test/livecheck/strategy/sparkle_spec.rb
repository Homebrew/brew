# typed: true
# frozen_string_literal: true

require "livecheck/strategy"
require "bundle_version"

RSpec.describe Homebrew::Livecheck::Strategy::Sparkle do
  subject(:sparkle) { described_class }

  def appcast_url = "https://www.example.com/example/appcast.xml"
  # The `item_hashes` data is used to create test appcast XML and expected
  # `Sparkle::Item` objects.
  sig { returns(T::Hash[Symbol, T::Hash[Symbol, String]]) }
  let(:item_hashes) do
    {
      # The 1.2.4 version is only used in tests as the basis for an item that
      # should be excluded (after modifications).
      v124: {
        title:                  "Version 1.2.4",
        release_notes_link:     "https://www.example.com/example/1.2.4.html",
        pub_date:               "Fri, 02 Jan 2021 01:23:45 +0000",
        url:                    "https://www.example.com/example/example-1.2.4.tar.gz",
        short_version:          "1.2.4",
        version:                "124",
        minimum_system_version: "10.10",
      },
      v123: {
        title:                  "Version 1.2.3",
        release_notes_link:     "https://www.example.com/example/1.2.3.html",
        pub_date:               "Fri, 01 Jan 2021 01:23:45 +0000",
        url:                    "https://www.example.com/example/example-1.2.3.tar.gz",
        short_version:          "1.2.3",
        version:                "123",
        minimum_system_version: "10.10",
      },
      v122: {
        title:                  "Version 1.2.2",
        release_notes_link:     "https://www.example.com/example/1.2.2.html",
        pub_date:               "Not a parseable date string",
        link:                   "https://www.example.com/example/example-1.2.2.tar.gz",
        short_version:          "1.2.2",
        version:                "122",
        minimum_system_version: "10.10",
      },
      v121: {
        title:                  "Version 1.2.1",
        release_notes_link:     "https://www.example.com/example/1.2.1.html",
        pub_date:               "Thu, 31 Dec 2020 01:23:45 +0000",
        os:                     "osx",
        url:                    "https://www.example.com/example/example-1.2.1.tar.gz",
        short_version:          "1.2.1",
        version:                "121",
        minimum_system_version: "10.10",
      },
      v120: {
        title:                  "Version 1.2.0",
        release_notes_link:     "https://www.example.com/example/1.2.0.html",
        pub_date:               "Wed, 30 Dec 2020 01:23:45 +0000",
        os:                     "macos",
        url:                    "https://www.example.com/example/example-1.2.0.tar.gz",
        short_version:          "1.2.0",
        version:                "120",
        minimum_system_version: "10.10",
      },
    }
  end
  let(:xml) do
    v123 = item_hashes.fetch(:v123)
    v123_item = <<~XML
      <item>
        <title>#{v123[:title]}</title>
        <sparkle:minimumSystemVersion>#{v123[:minimum_system_version]}</sparkle:minimumSystemVersion>
        <sparkle:releaseNotesLink>#{v123[:release_notes_link]}</sparkle:releaseNotesLink>
        <pubDate>#{v123[:pub_date]}</pubDate>
        <enclosure url="#{v123[:url]}" sparkle:shortVersionString="#{v123[:short_version]}" sparkle:version="#{v123[:version]}" length="12345678" type="application/octet-stream" sparkle:dsaSignature="ABCDEF+GHIJKLMNOPQRSTUVWXYZab/cdefghijklmnopqrst/uvwxyz1234567==" />
      </item>
    XML

    v122 = item_hashes.fetch(:v122)
    v122_item = <<~XML
      <item>
        <title>#{v122[:title]}</title>
        <link>#{v122[:link]}</link>
        <sparkle:minimumSystemVersion>#{v122[:minimum_system_version]}</sparkle:minimumSystemVersion>
        <sparkle:releaseNotesLink>#{v122[:release_notes_link]}</sparkle:releaseNotesLink>
        <pubDate>#{v122[:pub_date]}</pubDate>
        <sparkle:version>#{v122[:version]}</sparkle:version>
        <sparkle:shortVersionString>#{v122[:short_version]}</sparkle:shortVersionString>
      </item>
    XML

    v121 = item_hashes.fetch(:v121)
    v121_item_with_osx_os = <<~XML
      <item>
        <title>#{v121[:title]}</title>
        <sparkle:minimumSystemVersion>#{v121[:minimum_system_version]}</sparkle:minimumSystemVersion>
        <sparkle:releaseNotesLink>#{v121[:release_notes_link]}</sparkle:releaseNotesLink>
        <pubDate>#{v121[:pub_date]}</pubDate>
        <enclosure os="#{v121[:os]}" url="#{v121[:url]}" sparkle:shortVersionString="#{v121[:short_version]}" sparkle:version="#{v121[:version]}" length="12345678" type="application/octet-stream" sparkle:dsaSignature="ABCDEF+GHIJKLMNOPQRSTUVWXYZab/cdefghijklmnopqrst/uvwxyz1234567==" />
      </item>
    XML

    v120 = item_hashes.fetch(:v120)
    v120_item_with_macos_os = <<~XML
      <item>
        <title>#{v120[:title]}</title>
        <sparkle:minimumSystemVersion>#{v120[:minimum_system_version]}</sparkle:minimumSystemVersion>
        <sparkle:releaseNotesLink>#{v120[:release_notes_link]}</sparkle:releaseNotesLink>
        <pubDate>#{v120[:pub_date]}</pubDate>
        <enclosure os="#{v120[:os]}" url="#{v120[:url]}" sparkle:shortVersionString="#{v120[:short_version]}" sparkle:version="#{v120[:version]}" length="12345678" type="application/octet-stream" sparkle:dsaSignature="ABCDEF+GHIJKLMNOPQRSTUVWXYZab/cdefghijklmnopqrst/uvwxyz1234567==" />
      </item>
    XML

    # This main `appcast` data is intended as a relatively normal example.
    # As such, it also serves as a base for some other test data.
    appcast = create_appcast_xml <<~XML
      #{v123_item}
      #{v122_item}
      #{v121_item_with_osx_os}
      #{v120_item_with_macos_os}
    XML

    omitted_items = create_appcast_xml <<~XML
      #{v123_item.sub(%r{<(enclosure[^>]+?)\s*?/>}, '<\1 os="not-osx-or-macos" />')}
      #{v123_item.sub(/(<sparkle:minimumSystemVersion>)[^<]+?</m, '\1100<')}
      <item>
      </item>
    XML

    # Set the first item in a copy of `appcast` to a bad `minimumSystemVersion`
    # value, to test `MacOSVersion::Error` handling. The version string needs
    # to be something that cannot be adequately cleaned up by the related
    # `#gsub` call in `items_from_content`.
    bad_macos_version = appcast.sub(
      v123_item,
      v123_item.sub(
        /(<sparkle:minimumSystemVersion>)[^<]+?</m,
        '\1a1b2c3d<',
      ),
    )

    # Set the first item in a copy of `appcast` to the "beta" channel, to test
    # filtering items by channel using a `strategy` block.
    beta_channel_item = appcast.sub(
      v123_item,
      v123_item.sub(
        "</title>",
        "</title>\n<sparkle:channel>beta</sparkle:channel>",
      ),
    )

    v123 = item_hashes.fetch(:v123)
    no_versions_item = create_appcast_xml <<~XML
      <item>
        <title>Version</title>
        <sparkle:minimumSystemVersion>#{v123[:minimum_system_version]}</sparkle:minimumSystemVersion>
        <sparkle:releaseNotesLink>#{v123[:release_notes_link]}</sparkle:releaseNotesLink>
        <pubDate>#{v123[:pub_date]}</pubDate>
        <enclosure url="#{v123[:url]}" length="12345678" type="application/octet-stream" sparkle:dsaSignature="ABCDEF+GHIJKLMNOPQRSTUVWXYZab/cdefghijklmnopqrst/uvwxyz1234567==" />
      </item>
    XML

    no_items = create_appcast_xml

    undefined_namespace = appcast.sub(/\s*xmlns:sparkle="[^"]+"/, "")

    {
      appcast:,
      omitted_items:,
      bad_macos_version:,
      beta_channel_item:,
      no_versions_item:,
      no_items:,
      undefined_namespace:,
    }
  end
  let(:items) do
    {
      v124: Homebrew::Livecheck::Strategy::Sparkle::Item.new(
        title:                  item_hashes.fetch(:v124).fetch(:title),
        release_notes_link:     item_hashes.fetch(:v124).fetch(:release_notes_link),
        pub_date:               Time.parse(item_hashes.fetch(:v124).fetch(:pub_date)),
        url:                    item_hashes.fetch(:v124).fetch(:url),
        bundle_version:         Homebrew::BundleVersion.new(
          item_hashes.fetch(:v124).fetch(:short_version),
          item_hashes.fetch(:v124).fetch(:version),
        ),
        minimum_system_version: MacOSVersion.new(item_hashes.fetch(:v124).fetch(:minimum_system_version)),
      ),
      v123: Homebrew::Livecheck::Strategy::Sparkle::Item.new(
        title:                  item_hashes.fetch(:v123).fetch(:title),
        release_notes_link:     item_hashes.fetch(:v123).fetch(:release_notes_link),
        pub_date:               Time.parse(item_hashes.fetch(:v123).fetch(:pub_date)),
        url:                    item_hashes.fetch(:v123).fetch(:url),
        bundle_version:         Homebrew::BundleVersion.new(
          item_hashes.fetch(:v123).fetch(:short_version),
          item_hashes.fetch(:v123).fetch(:version),
        ),
        minimum_system_version: MacOSVersion.new(item_hashes.fetch(:v123).fetch(:minimum_system_version)),
      ),
      v122: Homebrew::Livecheck::Strategy::Sparkle::Item.new(
        title:                  item_hashes.fetch(:v122).fetch(:title),
        link:                   item_hashes.fetch(:v122).fetch(:link),
        release_notes_link:     item_hashes.fetch(:v122).fetch(:release_notes_link),
        # `#items_from_content` falls back to a default `pub_date` when
        # one isn't provided or can't be successfully parsed.
        pub_date:               Time.new(0),
        url:                    item_hashes.fetch(:v122).fetch(:link),
        bundle_version:         Homebrew::BundleVersion.new(
          item_hashes.fetch(:v122).fetch(:short_version),
          item_hashes.fetch(:v122).fetch(:version),
        ),
        minimum_system_version: MacOSVersion.new(item_hashes.fetch(:v122).fetch(:minimum_system_version)),
      ),
      v121: Homebrew::Livecheck::Strategy::Sparkle::Item.new(
        title:                  item_hashes.fetch(:v121).fetch(:title),
        release_notes_link:     item_hashes.fetch(:v121).fetch(:release_notes_link),
        pub_date:               Time.parse(item_hashes.fetch(:v121).fetch(:pub_date)),
        os:                     item_hashes.fetch(:v121).fetch(:os),
        url:                    item_hashes.fetch(:v121).fetch(:url),
        bundle_version:         Homebrew::BundleVersion.new(
          item_hashes.fetch(:v121).fetch(:short_version),
          item_hashes.fetch(:v121).fetch(:version),
        ),
        minimum_system_version: MacOSVersion.new(item_hashes.fetch(:v121).fetch(:minimum_system_version)),
      ),
      v120: Homebrew::Livecheck::Strategy::Sparkle::Item.new(
        title:                  item_hashes.fetch(:v120).fetch(:title),
        release_notes_link:     item_hashes.fetch(:v120).fetch(:release_notes_link),
        pub_date:               Time.parse(item_hashes.fetch(:v120).fetch(:pub_date)),
        os:                     item_hashes.fetch(:v120).fetch(:os),
        url:                    item_hashes.fetch(:v120).fetch(:url),
        bundle_version:         Homebrew::BundleVersion.new(
          item_hashes.fetch(:v120).fetch(:short_version),
          item_hashes.fetch(:v120).fetch(:version),
        ),
        minimum_system_version: MacOSVersion.new(item_hashes.fetch(:v120).fetch(:minimum_system_version)),
      ),
    }
  end
  let(:item_arrays) do
    item_arrays = {
      appcast:        [
        items[:v123],
        items[:v122],
        items[:v121],
        items[:v120],
      ],
      appcast_sorted: [
        items[:v123],
        items[:v121],
        items[:v120],
        items[:v122],
      ],
    }

    bad_macos_version_item = items[:v123].clone
    bad_macos_version_item.minimum_system_version = nil
    item_arrays[:bad_macos_version] = [
      bad_macos_version_item,
      items[:v122],
      items[:v121],
      items[:v120],
    ]

    beta_channel_item = items[:v123].clone
    beta_channel_item.channel = "beta"
    item_arrays[:beta_channel_item] = [
      beta_channel_item,
      items[:v122],
      items[:v121],
      items[:v120],
    ]

    no_versions_item = items[:v123].clone
    no_versions_item.title = "Version"
    no_versions_item.bundle_version = nil
    item_arrays[:no_versions_item] = [no_versions_item]

    item_arrays
  end

  def create_appcast_xml(items_str = "")
    <<~XML
      <?xml version="1.0" encoding="utf-8"?>
      <rss version="2.0" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
        <channel>
          <title>Example Changelog</title>
          <link>#{appcast_url}</link>
          <description>Most recent changes with links to updates.</description>
          <language>en</language>
          #{items_str}
        </channel>
      </rss>
    XML
  end

  describe "::match?" do
    it "returns true for an HTTP URL" do
      expect(sparkle.match?(appcast_url)).to be true
    end

    it "returns false for a non-HTTP URL" do
      expect(sparkle.match?("ftp://brew.sh/")).to be false
    end
  end

  describe "::items_from_content" do
    it "returns nil if content is blank" do
      expect(sparkle.items_from_content("")).to eq([])
    end

    it "returns an array of Items when given XML data", :aggregate_failures do
      items_from_appcast = sparkle.items_from_content(xml[:appcast])
      expect(items_from_appcast).to eq(item_arrays[:appcast])
      expect(items_from_appcast[0].title).to eq(item_hashes.fetch(:v123).fetch(:title))
      expect(items_from_appcast[0].pub_date).to eq(Time.parse(item_hashes.fetch(:v123).fetch(:pub_date)))
      expect(items_from_appcast[0].url).to eq(item_hashes.fetch(:v123).fetch(:url))
      expect(items_from_appcast[0].short_version).to eq(item_hashes.fetch(:v123).fetch(:short_version))
      expect(items_from_appcast[0].version).to eq(item_hashes.fetch(:v123).fetch(:version))

      expect(sparkle.items_from_content(xml[:bad_macos_version])).to eq(item_arrays[:bad_macos_version])
      expect(sparkle.items_from_content(xml[:beta_channel_item])).to eq(item_arrays[:beta_channel_item])
      expect(sparkle.items_from_content(xml[:no_versions_item])).to eq(item_arrays[:no_versions_item])
    end
  end

  describe "::filter_items" do
    it "removes items with a non-mac OS" do
      item = items[:v124].clone
      item.os = "not-osx-or-macos"
      expect(sparkle.filter_items(item_arrays[:appcast] + [item])).to eq(item_arrays[:appcast])
    end

    it "removes items with a prerelease minimumSystemVersion" do
      item = items[:v124].clone
      item.minimum_system_version = MacOSVersion.new("100")
      expect(sparkle.filter_items(item_arrays[:appcast] + [item])).to eq(item_arrays[:appcast])
    end
  end

  describe "::sort_items" do
    it "returns a sorted array of items" do
      expect(sparkle.sort_items(item_arrays[:appcast])).to eq(item_arrays[:appcast_sorted])
    end
  end

  # `#versions_from_content` sorts items by `pub_date` and `bundle_version`, so
  # these tests have to account for this behavior in the expected output.
  # For example, the version 122 item doesn't have a parseable `pub_date` and
  # the substituted default will cause it to be sorted last.
  describe "::versions_from_content" do
    subject(:subbed_items) { item_arrays[:appcast_sorted].map { |item| item.nice_version.sub("1", "0") } }

    def title_regex = /Version\s+v?(\d+(?:\.\d+)+)\s*$/i

    it "returns an array of version strings when given content", :aggregate_failures do
      versions = [items[:v123].nice_version]
      expect(sparkle.versions_from_content(xml[:appcast])).to eq(versions)
      expect(sparkle.versions_from_content(xml[:omitted_items])).to eq([])
      expect(sparkle.versions_from_content(xml[:beta_channel_item])).to eq(versions)
      expect(sparkle.versions_from_content(xml[:no_versions_item])).to eq([])
      expect(sparkle.versions_from_content(xml[:undefined_namespace])).to eq(versions)
    end

    it "returns an empty array if no items are found" do
      expect(sparkle.versions_from_content(xml[:no_items])).to eq([])
    end

    it "uses the version returned for an item" do
      # Returning a string from block
      expect(sparkle.versions_from_content(xml[:appcast]) { |item| item.nice_version&.sub("1", "0") })
        .to eq([subbed_items[0]])
    end

    it "uses the versions returned for all items" do
      # Returning an array of strings from block
      expect(
        sparkle.versions_from_content(xml[:appcast]) do |items|
          items.map { |item| item.nice_version&.sub("1", "0") }
        end,
      ).to eq(subbed_items)
    end

    it "selects the item without a channel" do
      expect(
        sparkle.versions_from_content(xml[:beta_channel_item]) do |items|
          items.find { |item| item.channel.nil? }&.nice_version
        end,
      ).to eq([items[:v121].nice_version])
    end

    it "extracts a version from the item title" do
      expect(sparkle.versions_from_content(xml[:appcast], title_regex) { |item, regex| item.title[regex, 1] })
        .to eq([item_hashes.fetch(:v123).fetch(:short_version)])
    end

    it "combines the first item's title and version" do
      v123 = item_hashes.fetch(:v123)
      expect(
        sparkle.versions_from_content(xml[:appcast], title_regex) do |items, regex|
          next if (item = items[0]).blank?

          match = item&.title&.match(regex)
          next if match.blank?

          "#{match[1]},#{item.version}"
        end,
      ).to eq(["#{v123[:short_version]},#{v123[:version]}"])
    end

    it "accepts a single version returned in an array" do
      expect(sparkle.versions_from_content(xml[:appcast], title_regex) { |item, regex| [item.title[regex, 1]] })
        .to eq([item_hashes.fetch(:v123).fetch(:short_version)])
    end

    it "accepts the short version method as a block" do
      expect(sparkle.versions_from_content(xml[:appcast],
                                           &:short_version)).to eq([item_hashes.fetch(:v123).fetch(:short_version)])
    end

    it "extracts all versions from item titles" do
      expect(
        sparkle.versions_from_content(xml[:appcast], title_regex) do |items, regex|
          items.map { |item| item.title[regex, 1] }
        end,
      ).to eq(item_arrays[:appcast_sorted].map(&:short_version))
    end

    it "allows a nil return from a block" do
      versions = sparkle.versions_from_content(xml[:appcast]) do |item|
        _ = item # To appease `brew style` without modifying arg name
        next
      end

      expect(versions).to eq([])
    end

    context "with an invalid block return type" do
      let(:versions) do
        sparkle.versions_from_content(xml[:appcast]) do |item|
          _ = item # To appease `brew style` without modifying arg name
          123
        end
      end

      it "raises an error" do
        expect { versions }.to raise_error(TypeError, Homebrew::Livecheck::Strategy::INVALID_BLOCK_RETURN_VALUE_MSG)
      end
    end

    it "errors if the first block argument uses an unhandled name" do
      expect { sparkle.versions_from_content(xml[:appcast]) { |something| something } }
        .to raise_error(ArgumentError, "First argument of Sparkle `strategy` block must be `item` or `items`")
    end
  end

  describe "::find_versions" do
    let(:match_data) do
      base = {
        matches: ["1.2.3,123"].to_h { |v| [v, Version.new(v)] },
        regex:   nil,
        url:     appcast_url,
      }

      {
        fetched:        base.merge({ content: xml[:appcast] }),
        cached:         base.merge({ cached: true }),
        cached_default: base.merge({ matches: {}, cached: true }),
      }
    end

    def appcast_regex = %r{/example[._-]v?(\d+(?:\.\d+)+)\.t}i

    it "finds versions in fetched content" do
      allow(Homebrew::Livecheck::Strategy).to receive(:page_content).and_return({ content: xml[:appcast] })

      expect(sparkle.find_versions(url: appcast_url))
        .to eq(match_data[:fetched])
    end

    it "finds versions in provided content" do
      expect(sparkle.find_versions(url: appcast_url, content: xml[:appcast]))
        .to eq(match_data[:cached])
    end

    it "finds versions in provided content with a strategy block" do
      # This `strategy` block is unnecessary but it's intended to test using a
      # regex in a `strategy` block.
      expect(sparkle.find_versions(url: appcast_url, regex: appcast_regex, content: xml[:appcast]) do |item, regex|
        match = item.url.match(regex)
        next if match.blank?

        compact_version = match[1].tr(".", "")
        "#{match[1]},#{compact_version}"
      end).to eq(match_data[:cached].merge({ regex: appcast_regex }))
    end

    it "returns default match_data when url is blank" do
      expect(sparkle.find_versions(url: "", content: xml[:appcast]))
        .to eq(match_data[:cached_default].merge({ url: "" }))
    end

    it "returns default match_data when content is blank" do
      expect(sparkle.find_versions(url: appcast_url, content: ""))
        .to eq(match_data[:cached_default])
    end

    it "errors if a regex is provided without a `strategy` block" do
      expect { sparkle.find_versions(url: appcast_url, regex: appcast_regex, content: xml[:appcast]) }
        .to raise_error(ArgumentError, "Sparkle only supports a regex when using a `strategy` block")
    end
  end
end
