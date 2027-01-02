# typed: strict
# frozen_string_literal: true

require "bundle/dsl"
require "bundle/package_types"
require "bundle/skipper"
require "bundle/trust"
require "trust"
require "utils/output"
require "bundle/installer/batch_install"
require "bundle/installer/batching"
require "bundle/installer/taps"

module Homebrew
  module Bundle
    module Installer
      extend ::Utils::Output::Mixin

      class InstallableEntry < T::Struct
        const :entry, Dsl::Entry
        const :verb, String
        const :cls, T.class_of(Homebrew::Bundle::PackageType)
        prop :install_name, String

        sig { returns(String) }
        def name = entry.name

        sig { returns(Homebrew::Bundle::EntryOptions) }
        def options = entry.options

        sig { returns(String) }
        def full_name
          T.cast(options.fetch(:full_name, name), String)
        end

        sig { returns(T.nilable(String)) }
        def tap_name
          ::Utils.tap_from_full_name(full_name)
        end
      end

      sig { void }
      def self.reset!
        Homebrew::Bundle.reset!
        Homebrew::Bundle::Cask.reset!
        Homebrew::Bundle::Tap.reset!
      end

      sig {
        params(
          entries:    T::Array[Dsl::Entry],
          global:     T::Boolean,
          file:       T.nilable(String),
          no_lock:    T::Boolean,
          no_upgrade: T::Boolean,
          verbose:    T::Boolean,
          force:      T::Boolean,
          quiet:      T::Boolean,
        ).returns(T::Boolean)
      }
      def self.install!(entries, global: false, file: nil, no_lock: false, no_upgrade: false, verbose: false,
                        force: false, quiet: false)
        installable_entries, failure = collect_installable_entries(entries)

        # Apply `trusted: true` Brewfile options before anything loads the entries.
        Homebrew::Bundle::Trust.entries(installable_entries.map(&:entry)).each do |type, name|
          Homebrew::Trust.trust!(type, name)
        end

        # Taps first: later entries can live in them, and `ensure_installed!` below
        # needs the ones the Brewfile itself provides to already be present.
        tap_entries, pending_entries = installable_entries.partition { |entry| entry.cls == Tap }
        success = tap_entries.count { |entry| install_entry!(entry, no_upgrade:, verbose:, force:, quiet:) }
        failure += tap_entries.size - success
        ::Tap.clear_cache if tap_entries.present?
        installed_taps = ensure_entry_taps_installed!(pending_entries, tap_entries:)

        formula_names = Set.new
        batchable, remaining = pending_entries.partition do |entry|
          homebrew_batchable?(entry, entries: installable_entries, installed_taps:, formula_names:)
        end

        if batchable.present?
          batch_success, batch_failure = batch_install_homebrew!(batchable, no_upgrade:, verbose:, force:, quiet:)
          success += batch_success
          failure += batch_failure
        end

        native_batches, remaining = remaining.partition do |entry|
          entry.cls.batch_installable?(entry.name, entry.options)
        end
        native_batches.group_by(&:cls).each_value do |batch|
          batch_success, batch_failure = batch_install_package_type!(batch, no_upgrade:, verbose:, force:, quiet:)
          success += batch_success
          failure += batch_failure
        end

        installed = remaining.count { |entry| install_entry!(entry, no_upgrade:, verbose:, force:, quiet:) }
        success += installed
        failure += remaining.size - installed

        unless failure.zero?
          require "utils"
          dependency = Utils.pluralize("dependency", failure)
          $stderr.puts Formatter.error "#{failure} Brewfile #{dependency} failed to install."
          return false
        end

        unless quiet
          require "utils"
          dependency = Utils.pluralize("dependency", success)
          puts Formatter.success "`brew bundle` complete. #{success} Brewfile #{dependency} now installed."
        end

        true
      end

      sig { params(entries: T::Array[Homebrew::Bundle::Dsl::Entry]).returns([T::Array[InstallableEntry], Integer]) }
      private_class_method def self.collect_installable_entries(entries)
        installable_entries = T.let([], T::Array[InstallableEntry])
        failure = 0
        entries.each do |entry|
          next if Homebrew::Bundle::Skipper.skip? entry

          name = entry.name
          options = entry.options
          type = entry.type
          cls = Homebrew::Bundle.installable(type)
          next if cls.nil? || !cls.install_supported?

          installable_entries << InstallableEntry.new(
            entry:, verb: cls.install_verb(name, options), cls:,
            install_name: T.cast(options.fetch(:full_name, name), String)
          )
        rescue => e
          report_install_error(entry.name, e)
          failure += 1
        end

        [installable_entries, failure]
      end

      sig { params(name: String, error: StandardError).void }
      def self.report_install_error(name, error)
        $stderr.puts Formatter.error("Failed to install #{name}: #{error}")
      end
      private_class_method :report_install_error
    end
  end
end
