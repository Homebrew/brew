# typed: strict
# frozen_string_literal: true

require "bundle/extensions/extension"
require "system_command"

module Homebrew
  module Bundle
    class Uv < Extension
      WithOptions = T.type_alias { T::Hash[Symbol, T.any(String, T::Array[String])] }
      Tool = T.type_alias { { name: String, with: T::Array[String], source: T.nilable(String) } }
      Checkable = T.type_alias { { name: String, options: WithOptions } }
      ToolEntry = T.type_alias { T.any(Tool, Checkable) }

      SOURCE_REQUIREMENT_REGEX = %r{\A(?:git\+|https?://)|\.git\z}
      # `uv tool list` reports a tool installed from a directory as an absolute
      # `file://` URL, and a hand-written Brewfile can name a path directly.
      # `uv tool install` also takes either spelling behind a `git+` prefix.
      # None of them resolves on another machine, so none is accepted, and a
      # tool installed from one is dumped without a `source:` rather than with
      # one that would then fail to parse.
      LOCAL_SOURCE_REGEX = %r{\A(?:git\+)?(?:file://|\.{0,2}/)}
      # `uv tool list` shows an additional requirement installed from a URL as
      # `name URL`, or as `namefile://path` for a local file, where
      # `uv tool install` only accepts `name @ URL`.
      WITH_DIRECT_REFERENCE_REGEX = %r{\A(\S+?)(?: (?=\S+://)|(?=file://))}

      sig { override.returns(Symbol) }
      def self.type = :uv

      sig { override.returns(String) }
      def self.check_label = "uv Tool"

      sig { override.returns(String) }
      def self.banner_name = "uv tools"

      sig { override.params(name: String, options: Homebrew::Bundle::EntryInputOptions).returns(Dsl::Entry) }
      def self.entry(name, options = {})
        unknown_options = options.keys - [:with, :source]
        raise "unknown options(#{unknown_options.inspect}) for uv" if unknown_options.present?

        with = options[:with]
        if !with.nil? && (!with.is_a?(Array) || with.any? { |requirement| !requirement.is_a?(String) })
          raise "options[:with](#{with.inspect}) should be an Array of String objects"
        end

        source = options.fetch(:source, nil)
        if !source.nil? && !source.is_a?(String)
          raise "options[:source](#{source.inspect}) should be a String object"
        end

        normalized_options = {}
        normalized_with = normalize_with(with || [])
        normalized_options[:with] = normalized_with if normalized_with.present?
        normalized_source = normalize_source(source)
        if normalized_source&.match?(LOCAL_SOURCE_REGEX)
          raise "options[:source](#{source.inspect}) is local to this machine so cannot be used in a Brewfile"
        end

        normalized_options[:source] = normalized_source if normalized_source.present?

        Dsl::Entry.new(:uv, name, normalized_options)
      end

      sig { override.void }
      def self.reset!
        @packages = T.let(nil, T.nilable(T::Array[Tool]))
        @installed_packages = T.let(nil, T.nilable(T::Array[Tool]))
        @requirements = T.let(nil, T.nilable(T::Hash[String, String]))
      end

      sig { override.returns(T.nilable(String)) }
      def self.cleanup_heading
        banner_name
      end

      sig { override.params(entries: T::Array[Dsl::Entry]).returns(T::Array[Object]) }
      def format_checkable(entries)
        checkable_entries(entries).map do |entry|
          { name: entry.name, options: entry.options }
        end
      end

      sig { override.params(package: Object, no_upgrade: T::Boolean).returns(T::Boolean) }
      def installed_and_up_to_date?(package, no_upgrade: false)
        self.class.package_installed?(
          self.class.dump_name(package),
          with:   self.class.dump_with(package),
          source: self.class.dump_source(package),
        ) && (no_upgrade || !self.class.package_outdated?(
          self.class.dump_name(package),
          with:   self.class.dump_with(package),
          source: self.class.dump_source(package),
        ))
      end
    end

    require_relative "uv/installation"
    require_relative "uv/parsing"
    require_relative "uv/packages"
  end
end
