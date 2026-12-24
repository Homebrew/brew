# typed: strict
# frozen_string_literal: true

module Homebrew
  module API
    # Byte-offset index into a signature-verified internal packages JWS
    # payload, so commands can parse only the entries they need instead of
    # the whole multi-megabyte document.
    #
    # The index is derived, unverified cache data guarded in layers: the
    # payload bytes it points into are signature-verified on every run,
    # loading requires the recorded top-level spans to tile that payload
    # exactly (so the formulae and casks section spans are provably the
    # real top-level values) and every lookup revalidates that its offsets
    # sit at the expected `"<name>":` key inside the requested section's
    # span and that the slice parses. A forged or stale index therefore
    # cannot inject unverified content or remap a name to another entry,
    # even a matching key in the other section; it fails validation and
    # callers fall back to a full parse when {Invalid} is raised.
    class PackagesIndex
      FORMAT_VERSION = 1
      SECTION_KEYS = %w[formulae casks].freeze
      # Bounds index building when payload bytes stop round-tripping through
      # `JSON.generate`; giving up just means no index is written.
      MAX_FALSE_MATCH_RETRIES = 100

      # Raised when index contents do not match the verified payload.
      class Invalid < RuntimeError; end

      sig { params(target: Pathname).returns(Pathname) }
      def self.path_for(target)
        Pathname("#{target}.payload.index")
      end

      sig { params(stat: File::Stat).returns(T::Hash[String, Integer]) }
      def self.source_fingerprint(stat)
        {
          "source_size"     => stat.size,
          "source_mtime_ns" => (stat.mtime.to_r * 1_000_000_000).to_i,
        }
      end

      sig { params(target: Pathname, payload: String, source_stat: File::Stat).returns(T.nilable(PackagesIndex)) }
      def self.load(target, payload:, source_stat:)
        data = JSON.parse(path_for(target).read(encoding: Encoding::UTF_8))
        return unless data.is_a?(Hash)
        return if data["version"] != FORMAT_VERSION
        return if source_fingerprint(source_stat).any? { |key, value| data[key] != value }
        return if data["payload_bytesize"] != payload.bytesize

        top_level = data["top_level"]
        sections = data.slice(*SECTION_KEYS)
        return unless top_level.is_a?(Hash)
        return unless sections.values.all?(Hash)
        return unless top_level_spans_tile_payload?(payload, top_level)

        new(payload:, source_stat:, top_level:, sections:)
      rescue SystemCallError, JSON::ParserError
        nil
      end

      # The recorded top-level spans must reconstruct the payload's
      # top-level object exactly: starting at the opening brace, each span
      # is immediately preceded by its own comma-separated JSON key and the
      # last ends at the closing brace. This proves every span, including
      # the section spans entry lookups are bounded by, is the real
      # top-level value for its key rather than an arbitrary or inflated
      # byte range.
      sig { params(payload: String, top_level: T::Hash[String, T.untyped]).returns(T::Boolean) }
      private_class_method def self.top_level_spans_tile_payload?(payload, top_level)
        return false if payload.byteslice(0, 1) != "{"

        spans = top_level.map do |key, location|
          offset, bytesize = location
          return false if !offset.is_a?(Integer) || !bytesize.is_a?(Integer) || bytesize.negative?

          [key.to_s, offset, bytesize]
        end
        spans.sort_by! { |_, offset, _| offset }

        position = 1
        spans.each_with_index do |(key, offset, bytesize), index|
          key_bytes = "#{key.to_json}:"
          key_bytes = ",#{key_bytes}" if index.positive?
          return false if payload.byteslice(position, key_bytes.bytesize) != key_bytes
          return false if position + key_bytes.bytesize != offset

          position = offset + bytesize
        end

        position + 1 == payload.bytesize && payload.byteslice(position, 1) == "}"
      end

      sig { returns(String) }
      attr_reader :payload

      sig { returns(File::Stat) }
      attr_reader :source_stat

      sig {
        params(payload: String, source_stat: File::Stat, top_level: T::Hash[String, T.untyped],
               sections: T::Hash[String, T::Hash[String, T.untyped]]).void
      }
      def initialize(payload:, source_stat:, top_level:, sections:)
        @payload = payload
        @source_stat = source_stat
        @top_level = top_level
        @sections = sections
      end
    end

    require_relative "packages_index/build"
    require_relative "packages_index/lookup"
  end
end
