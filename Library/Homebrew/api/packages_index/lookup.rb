# typed: strict
# frozen_string_literal: true

module Homebrew
  module API
    class PackagesIndex
      sig { params(name: String).returns(T.nilable(T::Hash[String, T.untyped])) }
      def formula_hash(name)
        entry_value("formulae", name)
      end

      sig { params(name: String).returns(T.nilable(T::Hash[String, T.untyped])) }
      def cask_hash(name)
        entry_value("casks", name)
      end

      sig { returns(T::Array[String]) }
      def formula_names
        @sections.fetch("formulae", {}).keys
      end

      sig { returns(T::Array[String]) }
      def cask_names
        @sections.fetch("casks", {}).keys
      end

      sig { params(name: String).returns(T::Boolean) }
      def formula_name?(name)
        @sections.fetch("formulae", {}).key?(name)
      end

      sig { params(name: String).returns(T::Boolean) }
      def cask_name?(name)
        @sections.fetch("casks", {}).key?(name)
      end

      # Names of the `section` entries whose JSON includes any of `texts`, found
      # without parsing any entry, or `nil` unless the recorded entries tile the
      # section, each right after its own comma-separated JSON key, so that no
      # byte goes unsearched.
      sig { params(section: String, texts: T::Array[String]).returns(T.nilable(T::Array[String])) }
      def names_including(section, texts)
        section_offset, section_bytesize = @top_level[section]
        return if !section_offset.is_a?(Integer) || !section_bytesize.is_a?(Integer)

        entries = @sections.fetch(section, {})
        position = section_offset + 1
        entries_tile_section = entries.each_with_index.all? do |(name, (offset, bytesize)), index|
          separator = index.positive? ? "," : ""
          key_bytes = "#{separator}#{name.to_json}:"
          next false if !offset.is_a?(Integer) || !bytesize.is_a?(Integer) || bytesize.negative?
          next false if offset != position + key_bytes.bytesize
          next false if payload.byteslice(position, key_bytes.bytesize) != key_bytes

          position = offset + bytesize
          true
        end
        return if !entries_tile_section || position + 1 != section_offset + section_bytesize

        entries.filter_map do |name, (offset, bytesize)|
          entry = payload.byteslice(offset, bytesize)
          name if entry && texts.any? { |text| entry.include?(text) }
        end
      end

      sig { params(key: String).returns(T.untyped) }
      def top_level_value(key)
        return if SECTION_KEYS.include?(key)

        location = @top_level[key]
        return if location.nil?

        slice_value(key, location)
      end

      private

      # Loading a package reads both its struct and its source hash, so keep
      # each frozen parse rather than parsing the same slice twice.
      sig { params(section: String, name: String).returns(T.nilable(T::Hash[String, T.untyped])) }
      def entry_value(section, name)
        location = @sections.fetch(section, {})[name]
        return if location.nil?

        @entry_values ||= T.let({}, T.nilable(T::Hash[[String, String], T::Hash[String, T.untyped]]))
        @entry_values[[section, name]] ||= begin
          section_location = @top_level[section]
          raise Invalid, "no #{section} span for the #{name} index entry" unless section_location.is_a?(Array)

          value = slice_value(name, location, within: section_location)
          raise Invalid, "#{section} index entry for #{name} is not a hash" unless value.is_a?(Hash)

          value
        end
      end

      # Revalidates a recorded location against the verified payload bytes:
      # it must be preceded by the expected JSON key, sit inside the given
      # load-validated span and parse cleanly.
      sig { params(name: String, location: T.untyped, within: T.untyped).returns(T.untyped) }
      def slice_value(name, location, within: nil)
        offset, bytesize = location
        key_bytes = "#{name.to_json}:"
        key_offset = offset - key_bytes.bytesize if offset.is_a?(Integer)
        if !offset.is_a?(Integer) || !bytesize.is_a?(Integer) ||
           key_offset.nil? || key_offset.negative? || (offset + bytesize) > payload.bytesize ||
           payload.byteslice(key_offset, key_bytes.bytesize) != key_bytes ||
           outside_span?(key_offset, offset + bytesize, within)
          raise Invalid, "index location for #{name} does not match the payload"
        end

        slice = payload.byteslice(offset, bytesize)
        raise Invalid, "index slice for #{name} is outside the payload" if slice.nil?

        begin
          JSON.parse(slice, freeze: true)
        rescue JSON::ParserError
          raise Invalid, "index slice for #{name} does not parse"
        end
      end

      sig { params(start_offset: Integer, end_offset: Integer, within: T.untyped).returns(T::Boolean) }
      def outside_span?(start_offset, end_offset, within)
        return false if within.nil?

        within_offset, within_bytesize = within
        return true if !within_offset.is_a?(Integer) || !within_bytesize.is_a?(Integer)

        start_offset < within_offset || end_offset > within_offset + within_bytesize
      end
    end
  end
end
