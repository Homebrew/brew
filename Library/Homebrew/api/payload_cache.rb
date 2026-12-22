# typed: strict
# frozen_string_literal: true

module Homebrew
  module API
    sig { params(target: Pathname).returns(Pathname) }
    private_class_method def self.jws_payload_cache_path(target)
      Pathname("#{target}.payload")
    end

    # Payload sidecars are only maintained for the internal packages files:
    # `brew cleanup --scrub` and `update.sh` only prune sidecars matching
    # `internal/packages.*.jws.json*` and the other `.jws.json` endpoints
    # are re-downloaded whenever they are used.
    sig { params(target: Pathname).returns(T::Boolean) }
    private_class_method def self.jws_payload_cacheable?(target)
      target.dirname == HOMEBREW_CACHE_API/"internal" &&
        target.basename.to_s.match?(/\Apackages\..*\.jws\.json\z/)
    end

    # The size and modification time identify which envelope a cached
    # payload was extracted from.
    sig { params(stat: File::Stat).returns(T::Hash[String, Integer]) }
    private_class_method def self.jws_source_fingerprint(stat)
      {
        "source_size"     => stat.size,
        "source_mtime_ns" => (stat.mtime.to_r * 1_000_000_000).to_i,
      }
    end

    # Returns the verified raw payload bytes, and the envelope stat they were
    # validated against, for an internal packages endpoint served entirely
    # from a fresh cached envelope's sidecar. Returns nil when a download,
    # revalidation or envelope parse is needed instead.
    sig {
      params(endpoint: String, stale_seconds: T.nilable(Integer))
        .returns(T.nilable([String, File::Stat]))
    }
    def self.cached_internal_packages_payload(endpoint, stale_seconds:)
      target = HOMEBREW_CACHE_API/endpoint
      return unless jws_payload_cacheable?(target)
      return if !target.exist? || target.empty?
      return unless skip_download?(target:, stale_seconds:)

      source_stat = target.stat
      payload = cached_jws_payload_string(target, source_stat:)
      return if payload.nil?

      [payload, source_stat]
    rescue SystemCallError
      nil
    end

    # Loads the signed payload of a `.jws.json` file from the sidecar cache
    # written after a previous verification, if it still matches the file.
    # The signature is verified on every load; only re-parsing the much
    # larger envelope is skipped.
    sig { params(target: Pathname).returns(T.nilable(T.any(T::Array[T.untyped], T::Hash[String, T.untyped]))) }
    private_class_method def self.cached_jws_payload(target)
      payload = cached_jws_payload_string(target, source_stat: target.stat)
      return if payload.nil?

      JSON.parse(payload, freeze: true)
    rescue SystemCallError, JSON::ParserError
      nil
    end

    sig { params(target: Pathname, source_stat: File::Stat).returns(T.nilable(String)) }
    private_class_method def self.cached_jws_payload_string(target, source_stat:)
      return unless jws_payload_cacheable?(target)

      expected_fingerprint = jws_source_fingerprint(source_stat)

      jws_payload_cache_path(target).open("rb") do |file|
        header_line = file.gets
        next if header_line.nil?

        header = JSON.parse(header_line)
        next unless header.is_a?(Hash)
        # Check the fingerprint before reading the payload so a stale
        # sidecar does not cost a wasted multi-megabyte read.
        next if expected_fingerprint.any? { |key, value| header[key] != value }

        protected_b64 = header["protected"]
        signature_b64 = header["signature"]
        next if !protected_b64.is_a?(String) || !signature_b64.is_a?(String)

        payload = file.read.force_encoding(Encoding::UTF_8)
        next unless verify_jws_signature(protected_b64, signature_b64, payload).nil?

        payload
      end
    rescue SystemCallError, ArgumentError, JSON::ParserError
      nil
    end

    # Writes the packages byte-offset index beside the payload sidecar so
    # later loads can parse only the entries they need.
    sig {
      params(target: Pathname, json_data: T.any(T::Array[T.untyped], T::Hash[String, T.untyped]),
             parsed: T.any(String, T::Array[T.anything], PackagesIndex::ParsedPayload),
             source_stat: File::Stat).void
    }
    private_class_method def self.write_jws_payload_index_cache(target, json_data, parsed:, source_stat:)
      return unless jws_payload_cacheable?(target)
      return unless json_data.is_a?(Hash)

      payload = json_data["payload"]
      return if !payload.is_a?(String) || !parsed.is_a?(Hash)

      PackagesIndex.write!(target, payload:, parsed:, source_stat:)
    end

    sig {
      params(target: Pathname, json_data: T.any(T::Array[T.untyped], T::Hash[String, T.untyped]),
             source_stat: File::Stat).void
    }
    private_class_method def self.write_jws_payload_cache(target, json_data, source_stat:)
      return unless jws_payload_cacheable?(target)
      # Never write to a user-owned cache as root, matching `skip_download?`.
      return if Homebrew.running_as_root_but_not_owned_by_root?
      return unless json_data.is_a?(Hash)

      homebrew_signature = homebrew_jws_signature(json_data)
      return if homebrew_signature.nil?

      payload = json_data["payload"]
      protected_b64 = homebrew_signature["protected"]
      signature_b64 = homebrew_signature["signature"]
      return if !payload.is_a?(String) || !protected_b64.is_a?(String) || !signature_b64.is_a?(String)

      header = JSON.generate({
        "protected" => protected_b64,
        "signature" => signature_b64,
        **jws_source_fingerprint(source_stat),
      })
      payload_cache_path = jws_payload_cache_path(target)
      temporary_path = Pathname("#{payload_cache_path}.tmp")
      begin
        temporary_path.open("wb") do |file|
          file.write(header, "\n", payload)
        end
        File.rename(temporary_path, payload_cache_path)
      ensure
        temporary_path.unlink if temporary_path.exist?
      end
    rescue SystemCallError
      nil
    end
  end
end
