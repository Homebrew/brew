# typed: strict
# frozen_string_literal: true

require "json"
require "uri"

module Homebrew
  # Validate tap sources independently of the more permissive installed and API formats.
  module PackageJSON
    Data = T.type_alias { T::Hash[String, Object] }

    sig { params(source: String, jsonc: T::Boolean).returns(Data) }
    def self.decode(source, jsonc:)
      data = JSON.parse(source, allow_comments: jsonc, allow_trailing_comma: jsonc, allow_duplicate_key: false)
      raise ArgumentError, "Expected a JSON object" unless data.is_a?(Hash)

      data
    end

    sig { params(data: Data, path: Pathname, identity: String, keys: T::Array[String]).void }
    def self.validate!(data, path:, identity:, keys:)
      object(data, keys: [identity, *keys, "version", "url", "sha256", "desc", "homepage"])
      if data.key?(identity) && data[identity] != path.stem
        raise ArgumentError, "Package #{identity} must match the filename"
      end

      data.delete(identity)
      version = string(data.fetch("version"), "version")
      raise ArgumentError, "Invalid version" if %w[. ..].include?(version) || version.match?(%r{[[:cntrl:]/\\]})

      url(data.fetch("url"))
      url(data["homepage"]) if data.key?("homepage")
      string(data["desc"], "desc") if data.key?("desc")
      checksum(data.fetch("sha256"))
    end

    sig { params(value: Object).returns(String) }
    def self.url(value)
      text = string(value, "url")
      uri = URI.parse(text)
      return text if uri.is_a?(URI::HTTP) && uri.host.present?
      return text if uri.is_a?(URI::File) && uri.path&.start_with?("/")

      raise ArgumentError, "Invalid URL"
    rescue URI::InvalidURIError => e
      raise ArgumentError, e.message
    end

    sig { params(value: Object).returns(String) }
    def self.checksum(value)
      digest = string(value, "sha256")
      raise ArgumentError, "Expected a SHA-256 checksum" unless /\A[0-9a-f]{64}\z/.match?(digest)

      digest
    end

    sig { params(value: Object, keys: T::Array[String]).returns(Data) }
    def self.object(value, keys:)
      raise ArgumentError, "Expected a JSON object" unless value.is_a?(Hash)

      unknown = value.keys - keys
      raise ArgumentError, "Unknown JSON keys: #{unknown.join(", ")}" if unknown.any?

      value
    end

    sig { params(value: Object, key: String, blank: T::Boolean).returns(String) }
    def self.string(value, key, blank: false)
      if !value.is_a?(String) || value.include?("\0") || (!blank && value.blank?)
        raise ArgumentError, "Invalid string for #{key}"
      end

      value
    end

    sig { params(value: Object, key: String).returns(Integer) }
    def self.integer(value, key)
      raise ArgumentError, "Invalid integer for #{key}" if !value.is_a?(Integer) || value.negative?

      value
    end

    sig { params(value: Object, key: String).returns(T::Array[String]) }
    def self.strings(value, key)
      raise ArgumentError, "Expected an array for #{key}" unless value.is_a?(Array)

      value.map { |item| string(item, key) }
    end
  end
end
