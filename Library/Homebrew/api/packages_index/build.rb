# typed: strict
# frozen_string_literal: true

module Homebrew
  module API
    class PackagesIndex
      # Builds and persists an index for a freshly verified and parsed
      # payload. Failing to build or write one only costs the fast path.
      sig {
        params(target: Pathname, payload: String, parsed: T::Hash[String, T.untyped],
               source_stat: File::Stat).void
      }
      def self.write!(target, payload:, parsed:, source_stat:)
        # Never write to a user-owned cache as root, matching `skip_download?`.
        return if Homebrew.running_as_root_but_not_owned_by_root?
        return if (data = build(payload:, parsed:)).nil?

        data = {
          "version"          => FORMAT_VERSION,
          **source_fingerprint(source_stat),
          "payload_bytesize" => payload.bytesize,
          **data,
        }
        index_path = path_for(target)
        temporary_path = Pathname("#{index_path}.tmp")
        begin
          temporary_path.write(JSON.generate(data))
          File.rename(temporary_path, index_path)
        ensure
          temporary_path.unlink if temporary_path.exist?
        end
      rescue SystemCallError
        nil
      end

      # Locates every top-level value and every formula and cask entry in the
      # payload bytes. Offsets are found by searching for each JSON key in
      # document order and validating that the following bytes byte-match the
      # entry's `JSON.generate` round trip, so every recorded offset provably
      # reproduces the canonical parse.
      sig {
        params(payload: String, parsed: T::Hash[String, T.untyped])
          .returns(T.nilable(T::Hash[String, T::Hash[String, [Integer, Integer]]]))
      }
      def self.build(payload:, parsed:)
        data = T.let({ "top_level" => {} }, T::Hash[String, T::Hash[String, [Integer, Integer]]])
        SECTION_KEYS.each { |section| data[section] = {} }
        retries = 0
        position = 0

        parsed.each do |key, value|
          location = locate(payload, key, value, position)
          return nil if location.nil?

          value_start, value_bytesize = location
          data.fetch("top_level")[key] = [value_start, value_bytesize]

          if SECTION_KEYS.include?(key) && value.is_a?(Hash)
            entry_position = value_start
            value.each do |name, entry|
              entry_location = T.let(nil, T.nilable([Integer, Integer]))
              loop do
                entry_location = locate(payload, name, entry, entry_position)
                break unless entry_location.nil?

                retries += 1
                return nil if retries > MAX_FALSE_MATCH_RETRIES

                next_position = payload.byteindex("#{name.to_json}:", entry_position)
                return nil if next_position.nil?

                entry_position = next_position + 1
              end

              entry_start, entry_bytesize = entry_location
              data.fetch(key)[name] = [entry_start, entry_bytesize]
              entry_position = entry_start + entry_bytesize
            end
          end

          position = value_start + value_bytesize
        end

        data
      end

      # Finds `"<key>":<value>` at or after `position`, returning the value's
      # byte offset and length only when the payload bytes match the value's
      # canonical serialisation exactly.
      sig {
        params(payload: String, key: String, value: T.untyped, position: Integer)
          .returns(T.nilable([Integer, Integer]))
      }
      private_class_method def self.locate(payload, key, value, position)
        key_bytes = "#{key.to_json}:"
        key_position = payload.byteindex(key_bytes, position)
        return if key_position.nil?

        value_bytes = JSON.generate(value)
        value_start = key_position + key_bytes.bytesize
        return if payload.byteslice(value_start, value_bytes.bytesize) != value_bytes

        [value_start, value_bytes.bytesize]
      end
    end
  end
end
