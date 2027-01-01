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

    # Update the generated bottle object without reformatting the rest of the recipe.
    sig { params(path: Pathname, block: T.proc.params(data: Data).void).void }
    def self.update_bottle(path, &block)
      source = path.read
      data = decode(source, jsonc: true)
      yield data

      bottle = JSON.pretty_generate(data.fetch("bottle")).gsub("\n", "\n  ")
      start, finish, root = bottle_positions(source)
      if start
        source.bytesplice(start, finish - start, bottle)
      elsif root
        source.bytesplice(root, 0, %Q(\n  "bottle": #{bottle},))
      end
      raise ArgumentError, "Could not update bottle in #{path}" if decode(source, jsonc: true) != data

      path.atomic_write(source)
    end

    sig { params(source: String).returns([T.nilable(Integer), Integer, T.nilable(Integer)]) }
    private_class_method def self.bottle_positions(source)
      require "strscan"

      # The parser has already checked the syntax. Skip strings and comments when
      # locating the opening brace and the bounds of the top-level bottle object.
      scanner = StringScanner.new(source)
      depth = T.let(0, Integer)
      root = T.let(nil, T.nilable(Integer))
      start = T.let(nil, T.nilable(Integer))
      key = T.let(false, T::Boolean)
      until scanner.eos?
        next if scanner.skip(%r{\s+|//[^\n]*|/\*.*?\*/}m)

        if (string = scanner.scan(/"(?:[^"\\]|\\.)*"/))
          key = depth == 1 && JSON.parse(string) == "bottle"
        elsif scanner.skip(/\{/)
          root ||= scanner.pos
          start = scanner.pos - 1 if depth == 1 && key
          depth += 1
        elsif scanner.skip(/\}/)
          depth -= 1
          break if depth == 1 && start
        else
          scanner.getch
        end
      end

      [start, scanner.pos, root]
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
