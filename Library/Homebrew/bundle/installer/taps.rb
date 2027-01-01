# typed: strict
# frozen_string_literal: true

module Homebrew
  module Bundle
    module Installer
      sig {
        params(
          entry:          InstallableEntry,
          entries:        T::Array[InstallableEntry],
          installed_taps: T::Array[String],
        ).returns(T::Array[String])
      }
      def self.tap_dependencies(entry, entries:, installed_taps:)
        return [] unless [Brew, Cask].include?(entry.cls)

        if (tap_name = entry.tap_name)
          return installed_taps.exclude?(tap_name) ? [tap_name] : []
        end

        tap_names = entries.filter_map do |tap_entry|
          tap_entry.name if tap_entry.cls == Tap && installed_taps.exclude?(tap_entry.name)
        end
        return [] if tap_names.empty?
        return [] unless unavailable_without_tap?(entry)

        tap_names
      end

      sig { params(entry: InstallableEntry).returns(T::Boolean) }
      def self.unavailable_without_tap?(entry)
        require "api"

        case entry.cls.name
        when "Homebrew::Bundle::Brew"
          !Homebrew::API.formula_name?(entry.name) &&
            Homebrew::API.formula_aliases.exclude?(entry.name) &&
            Homebrew::API.formula_renames.exclude?(entry.name)
        when "Homebrew::Bundle::Cask"
          !Homebrew::API.cask_token?(entry.name) &&
            Homebrew::API.cask_renames.exclude?(entry.name)
        else
          # Unreachable: `tap_dependencies` only passes `Brew` and `Cask` entries.
          # simplecov:disable
          false
          # simplecov:enable
        end
      rescue => e
        opoo <<~EOS
          Could not check API metadata: #{e}
          Treating `#{entry.name}` as dependent on Brewfile taps.
        EOS
        true
      end
      private_class_method :unavailable_without_tap?

      # Installs the taps that entries live in but the Brewfile does not list, returning
      # the names of every tap now installed.
      sig {
        params(
          entries:     T::Array[InstallableEntry],
          tap_entries: T::Array[InstallableEntry],
        ).returns(T::Array[String])
      }
      def self.ensure_entry_taps_installed!(entries, tap_entries:)
        require "tap"

        installed_taps = Tap.installed_taps
        entries.each do |entry|
          tap_with_name = case entry.cls.name
          when "Homebrew::Bundle::Brew" then ::Tap.with_formula_name(entry.full_name)
          when "Homebrew::Bundle::Cask" then ::Tap.with_cask_token(entry.full_name)
          end
          next unless tap_with_name

          tap = tap_with_name.first
          next if installed_taps.include?(tap.name)
          next if tap_entries.any? { |tap_entry| tap_entry.name == tap.name }

          tap.ensure_installed!
          installed_taps << tap.name
        end
        installed_taps
      end
      private_class_method :ensure_entry_taps_installed!
    end
  end
end
