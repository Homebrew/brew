# typed: strict
# frozen_string_literal: true

module Homebrew
  module Bundle
    class Cask
      sig {
        params(name: String, no_upgrade: T::Boolean, options: Homebrew::Bundle::EntryOption).returns(T::Boolean)
      }
      def self.installable_or_upgradable?(name, no_upgrade: false, **options)
        !cask_installed?(name) || upgrading?(no_upgrade, name, options)
      end

      sig { params(cask: String, no_upgrade: T::Boolean).returns(T::Boolean) }
      def self.cask_installed_and_up_to_date?(cask, no_upgrade: false)
        return false if cask_tap_changed?(cask)
        return false unless cask_installed?(cask)
        return true if no_upgrade

        !cask_upgradable?(cask)
      end

      sig { params(name: String, options: Homebrew::Bundle::EntryOptions).returns(T::Boolean) }
      def self.cask_tap_changed?(name, options = {})
        full_name = options.fetch(:full_name, name)
        return false unless full_name.is_a?(String)
        return false unless Utils.full_name?(full_name)

        require "cask/cask_loader"
        return false unless (token_tap_type = ::Cask::CaskLoader.tap_cask_token_type(full_name, warn: false))

        token, tap, = token_tap_type
        casks.any? { |cask| cask.to_s == token && cask.tap != tap }
      end

      sig { params(cask: String, array: T::Array[String]).returns(T::Boolean) }
      def self.cask_in_array?(cask, array)
        return true if array.include?(cask)

        array.include?(Utils.name_from_full_name(cask))
      end

      sig { params(cask: String).returns(T::Boolean) }
      def self.cask_installed?(cask)
        return true if cask_in_array?(cask, installed_casks)

        old_name = cask_oldnames[cask]
        old_name ||= cask_oldnames[Utils.name_from_full_name(cask)]
        return false unless old_name
        return false unless cask_in_array?(old_name, installed_casks)

        opoo "#{cask} was renamed to #{old_name}"

        true
      end

      sig { params(cask: String).returns(T::Boolean) }
      def self.cask_upgradable?(cask)
        cask_in_array?(cask, outdated_casks)
      end

      sig { params(name: String, options: Homebrew::Bundle::EntryOptions).returns(T::Boolean) }
      def self.pin_needed?(name, options)
        return false if options[:pin] != true || !cask_installed?(name)

        casks.none? { |cask| cask.to_s == name && cask.pinned? }
      end

      sig { returns(T::Array[String]) }
      def self.installed_casks
        @installed_casks ||= cask_names
      end

      sig { returns(T::Array[String]) }
      def self.outdated_casks
        @outdated_casks ||= outdated_cask_names
      end

      sig { returns(T::Array[String]) }
      def self.cask_names
        @cask_names ||= casks.map(&:to_s)
      end

      sig { returns(T::Array[String]) }
      def self.outdated_cask_names
        return [] unless Bundle.cask_installed?

        casks.reject(&:pinned?)
             .select { |c| c.outdated?(greedy: false) }
             .map(&:to_s)
      end

      sig { params(cask_name: String).returns(T::Boolean) }
      def self.cask_is_outdated_using_greedy?(cask_name)
        return false unless Bundle.cask_installed?

        cask = casks.find { |installed_cask| installed_cask.to_s == cask_name }
        return false if cask.nil? || cask.pinned?

        cask.outdated?(greedy: true)
      end
    end
  end
end
