# typed: strict
# frozen_string_literal: true

require "bundle/extensions/extension"
require "json"

module Homebrew
  module Bundle
    class MacAppStore < Extension
      class App < T::Struct
        const :id, String
        const :name, String
      end
      CheckablePackages = T.type_alias { T.any(T::Array[Object], T::Hash[Integer, String]) }

      sig { override.returns(Symbol) }
      def self.type = :mas

      sig { override.returns(String) }
      def self.check_label = "App"

      sig { override.returns(String) }
      def self.banner_name = "Mac App Store dependencies"

      sig { override.returns(Symbol) }
      def self.legacy_check_step
        :apps_to_install
      end

      sig { override.returns(T::Boolean) }
      def self.add_supported?
        false
      end

      sig { override.returns(T.nilable(String)) }
      def self.cleanup_heading
        "Mac App Store apps"
      end

      sig { override.params(name: String, options: Homebrew::Bundle::EntryInputOptions).returns(Dsl::Entry) }
      def self.entry(name, options = {})
        id = options[:id]
        raise "options[:id](#{id}) should be an Integer object" unless id.is_a? Integer

        Dsl::Entry.new(type, name, id:)
      end

      sig { override.void }
      def self.reset!
        @apps = T.let(nil, T.nilable(T::Array[[String, String]]))
        @packages = T.let(nil, T.nilable(T::Array[App]))
        @installed_app_ids = T.let(nil, T.nilable(T::Array[String]))
        @outdated_app_ids = T.let(nil, T.nilable(T::Array[String]))
      end

      sig { params(item: String).returns(App) }
      def self.parse_cleanup_item(item)
        parsed = JSON.parse(item)
        raise TypeError, "Invalid Mac App Store cleanup item: #{item}" unless parsed.is_a?(Hash)

        id = parsed["id"]
        name = parsed["name"]
        raise TypeError, "Invalid Mac App Store cleanup item: #{item}" if !id.is_a?(String) || !name.is_a?(String)

        App.new(id:, name:)
      end

      sig { override.params(entries: T::Array[Dsl::Entry]).returns(T::Array[Object]) }
      def format_checkable(entries)
        checkable_entries(entries).map do |entry|
          [T.cast(entry.options.fetch(:id), Integer), entry.name]
        end
      end

      sig { override.params(packages: CheckablePackages, no_upgrade: T::Boolean).returns(T::Array[String]) }
      def exit_early_check(packages, no_upgrade:)
        (packages.is_a?(Hash) ? packages.to_a : packages).each do |id, name|
          next if installed_and_up_to_date?(id, no_upgrade:)

          return [failure_reason(name, no_upgrade:)]
        end
        []
      end

      sig { override.params(packages: CheckablePackages, no_upgrade: T::Boolean).returns(T::Array[String]) }
      def full_check(packages, no_upgrade:)
        (packages.is_a?(Hash) ? packages.to_a : packages)
          .reject { |id, _name| installed_and_up_to_date?(id, no_upgrade:) }
          .map { |_id, name| failure_reason(name, no_upgrade:) }
      end

      sig { override.params(package: Object, no_upgrade: T::Boolean).returns(String) }
      def failure_reason(package, no_upgrade:)
        reason = no_upgrade ? "needs to be installed." : "needs to be installed or updated."
        "#{self.class.check_label} #{package} #{reason}"
      end

      sig { override.params(package: Object, no_upgrade: T::Boolean).returns(T::Boolean) }
      def installed_and_up_to_date?(package, no_upgrade: false)
        self.class.app_id_installed_and_up_to_date?(T.cast(package, Integer), no_upgrade:)
      end
    end

    require_relative "mac_app_store/inventory"
    require_relative "mac_app_store/installation"
  end
end
