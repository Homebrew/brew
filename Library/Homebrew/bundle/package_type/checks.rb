# typed: strict
# frozen_string_literal: true

module Homebrew
  module Bundle
    class PackageType
      sig {
        params(
          entries:             T::Array[Dsl::Entry],
          exit_on_first_error: T::Boolean,
          no_upgrade:          T::Boolean,
          verbose:             T::Boolean,
        ).returns(T::Array[String])
      }
      def self.check(entries, exit_on_first_error: false, no_upgrade: false, verbose: false)
        new.find_actionable(entries, exit_on_first_error:, no_upgrade:, verbose:)
      end

      sig { params(packages: T::Array[Object], no_upgrade: T::Boolean).returns(T::Array[String]) }
      def exit_early_check(packages, no_upgrade:)
        packages.each do |pkg|
          next if installed_and_up_to_date?(pkg, no_upgrade:)

          return [failure_reason(pkg, no_upgrade:)]
        end
        []
      end

      sig { overridable.params(name: Object, no_upgrade: T::Boolean).returns(String) }
      def failure_reason(name, no_upgrade:)
        reason = if no_upgrade && Bundle.upgrade_formulae.exclude?(name)
          "needs to be installed."
        else
          "needs to be installed or updated."
        end
        "#{self.class.check_label} #{name} #{reason}"
      end

      sig { params(packages: T::Array[Object], no_upgrade: T::Boolean).returns(T::Array[String]) }
      def full_check(packages, no_upgrade:)
        packages.reject { |pkg| installed_and_up_to_date?(pkg, no_upgrade:) }
                .map { |pkg| failure_reason(pkg, no_upgrade:) }
      end

      sig { params(all_entries: T::Array[Dsl::Entry]).returns(T::Array[Dsl::Entry]) }
      def checkable_entries(all_entries)
        require "bundle/skipper"
        all_entries.filter_map do |entry|
          next if entry.type != self.class.type
          next if Bundle::Skipper.skip?(entry)

          entry
        end
      end

      sig { params(entries: T::Array[Dsl::Entry]).returns(T::Array[Object]) }
      def format_checkable(entries)
        checkable_entries(entries).map(&:name)
      end

      sig { params(_pkg: Object, no_upgrade: T::Boolean).returns(T::Boolean) }
      def installed_and_up_to_date?(_pkg, no_upgrade: false)
        raise NotImplementedError
      end

      sig {
        params(
          entries:             T::Array[Dsl::Entry],
          exit_on_first_error: T::Boolean,
          no_upgrade:          T::Boolean,
          verbose:             T::Boolean,
        ).returns(T::Array[String])
      }
      def find_actionable(entries, exit_on_first_error: false, no_upgrade: false, verbose: false)
        requested = format_checkable(entries)

        if exit_on_first_error
          exit_early_check(requested, no_upgrade:)
        else
          full_check(requested, no_upgrade:)
        end
      end
    end
  end
end
