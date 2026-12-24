# typed: strict
# frozen_string_literal: true

require "bundle/extensions/extension"

module Homebrew
  module Bundle
    class Cargo < Extension
      SourceOptions = T.type_alias { T::Hash[Symbol, String] }
      Crate = T.type_alias { { name: String, source: T.nilable(String) } }
      Checkable = T.type_alias { { name: String, options: SourceOptions } }
      CrateEntry = T.type_alias { T.any(Crate, Checkable) }

      # `cargo install --list` reports the origin of anything not installed from a
      # registry, as either a git URL or a local path. Only a git URL that resolves
      # from another machine is supported here, so neither a path nor the `file://`
      # scheme is accepted. `--git` rejects an scp-style remote, so a scheme is
      # required too.
      GIT_SOURCE_REGEX = %r{\A(?:ssh|git|https?)://}
      GIT_REFERENCE_KEYS = %w[branch tag rev].freeze
      PACKAGE_LIST_REGEX = /\A(?<name>[^\s:]+)\s+v(?<version>[0-9A-Za-z.+-]+)(?:\s+\((?<origin>[^)]+)\))?/

      sig { override.returns(Symbol) }
      def self.type = :cargo

      sig { override.returns(String) }
      def self.check_label = "Cargo Package"

      sig { override.returns(String) }
      def self.banner_name = "Cargo packages"

      sig { override.params(name: String, options: Homebrew::Bundle::EntryInputOptions).returns(Dsl::Entry) }
      def self.entry(name, options = {})
        unknown_options = options.keys - [:source]
        raise "unknown options(#{unknown_options.inspect}) for cargo" if unknown_options.present?

        source = options.fetch(:source, nil)
        if !source.nil? && !source.is_a?(String)
          raise "options[:source](#{source.inspect}) should be a String object"
        end

        normalized_options = {}
        if source.present?
          normalized_source = normalize_source(source)
          raise "options[:source](#{source.inspect}) should be a git URL" if normalized_source.nil?

          selector = normalized_source.partition("?").last
          if selector.present? && GIT_REFERENCE_KEYS.exclude?(selector.partition("=").first)
            raise "options[:source](#{source.inspect}) should select a branch, tag or rev"
          end

          normalized_options[:source] = normalized_source
        end

        Dsl::Entry.new(:cargo, name, normalized_options)
      end

      sig { override.void }
      def self.reset!
        @packages = T.let(nil, T.nilable(T::Array[Crate]))
        @installed_packages = T.let(nil, T.nilable(T::Array[Crate]))
      end

      sig { override.returns(T.nilable(String)) }
      def self.cleanup_heading
        banner_name
      end

      sig { override.returns(String) }
      def self.package_manager_name
        "rust"
      end

      sig { override.returns(T.nilable(Pathname)) }
      def self.package_manager_executable
        which("cargo", ORIGINAL_PATHS)
      end

      sig { override.params(package: Object).returns(String) }
      def self.dump_name(package)
        T.cast(package, CrateEntry)[:name]
      end

      sig { params(package: Object).returns(T.nilable(String)) }
      def self.dump_source(package)
        package = T.cast(package, CrateEntry)
        return package[:source] if package.key?(:source)

        package[:options].fetch(:source, nil)
      end

      sig { override.params(package: Object).returns(String) }
      def self.dump_entry(package)
        line = super
        source = dump_source(package)
        line = "#{line}, source: #{quote(source)}" if source.present?

        line
      end

      sig {
        override.params(
          name:   String,
          with:   T.nilable(T::Array[String]),
          source: T.nilable(String),
        ).returns(Object)
      }
      def self.package_record(name, with: nil, source: nil)
        _ = with

        crate_record(name, source:)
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
          source: self.class.dump_source(package),
        ) && (no_upgrade || !self.class.package_outdated?(
          self.class.dump_name(package),
          source: self.class.dump_source(package),
        ))
      end
    end

    require_relative "cargo/inventory"
    require_relative "cargo/installation"
  end
end
