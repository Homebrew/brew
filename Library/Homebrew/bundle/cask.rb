# typed: strict
# frozen_string_literal: true

require "utils"
require "utils/output"
require "bundle/package_type"
require "trust"

module Homebrew
  module Bundle
    class Cask < Homebrew::Bundle::PackageType
      extend ::Utils::Output::Mixin

      sig { override.returns(Symbol) }
      def self.type = :cask

      sig { override.returns(String) }
      def self.check_label = "Cask"

      sig { override.void }
      def self.reset!
        @casks = T.let(nil, T.nilable(T::Array[::Cask::Cask]))
        @cask_names = T.let(nil, T.nilable(T::Array[String]))
        @cask_oldnames = T.let(nil, T.nilable(T::Hash[String, String]))
        @installed_casks = T.let(nil, T.nilable(T::Array[String]))
        @outdated_casks = T.let(nil, T.nilable(T::Array[String]))
      end

      sig { returns(T::Array[::Cask::Cask]) }
      def self.casks
        return [] unless Bundle.cask_installed?

        require "cask/caskroom"
        @casks ||= T.let(::Cask::Caskroom.casks, T.nilable(T::Array[::Cask::Cask]))
      end

      # Override makes `name` a required argument unlike the parent's default-argument signature.
      # rubocop:disable Sorbet/AllowIncompatibleOverride
      sig {
        override(allow_incompatible: true).params(name: String, options: Homebrew::Bundle::EntryOptions).returns(String)
      }
      # rubocop:enable Sorbet/AllowIncompatibleOverride
      def self.install_verb(name, options = {})
        return "Reinstalling" if cask_tap_changed?(name, options)
        return "Pinning" if pin_needed?(name, options)
        return "Installing" if !cask_installed?(name) || !upgrading?(false, name, options)

        "Upgrading"
      end

      sig { override.params(entries: T::Array[Dsl::Entry]).returns(T::Array[Object]) }
      def format_checkable(entries)
        checkable_entries(entries).map { |entry| entry.options.fetch(:full_name, entry.name).to_s.downcase }
      end

      sig { override.params(cask: Object, no_upgrade: T::Boolean).returns(T::Boolean) }
      def installed_and_up_to_date?(cask, no_upgrade: false)
        raise "cask must be a String, got #{cask.class}: #{cask}" unless cask.is_a?(String)

        self.class.cask_installed_and_up_to_date?(cask, no_upgrade:)
      end
    end

    require_relative "cask/installation"
    require_relative "cask/status"
    require_relative "cask/dump"
  end
end
