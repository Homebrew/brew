# typed: strict
# frozen_string_literal: true

module Homebrew
  module Bundle
    class Brew
      sig { params(formula: String, no_upgrade: T::Boolean).returns(T::Boolean) }
      def self.formula_installed_and_up_to_date?(formula, no_upgrade: false)
        return false if formula_tap_changed?(formula)
        return false unless formula_installed?(formula)
        return true if no_upgrade_with_args?(no_upgrade, formula)

        !formula_upgradable?(formula)
      end

      sig { params(formula: String, options: Homebrew::Bundle::EntryOptions).returns(T.nilable(T::Boolean)) }
      def self.link_status_to_check(formula, options)
        unless options.key?(:link)
          return case formula_dump_link_status(formula)
          when true
            false
          when false
            true
          end
        end

        expected_link_status?(options[:link], keg_only: installed_formula(formula).keg_only?)
      end

      sig { params(name: String).returns(Formula) }
      def self.installed_formula(name)
        Formula[name]
      rescue FormulaUnavailableError
        # A formula that was deleted from its tap is loaded from its keg.
        keg = Keg.from_rack(HOMEBREW_CELLAR/Utils.name_from_full_name(name))
        raise if keg.nil? || formula_tap_changed?(name)

        Formulary.from_path(Formulary.keg_formula_path(keg, keg.name))
      end

      sig { params(link: Homebrew::Bundle::EntryOption, keg_only: T::Boolean).returns(T::Boolean) }
      def self.expected_link_status?(link, keg_only:)
        case link
        when :overwrite, true
          true
        when false
          false
        else
          !keg_only
        end
      end

      sig { params(formula: String).returns(T.nilable(T::Boolean)) }
      def self.formula_dump_link_status(formula)
        (
          @formulae_by_full_name&.[](formula) ||
          @formulae_by_name&.[](Utils.name_from_full_name(formula))
        )&.fetch(:link?)
      end

      sig { params(no_upgrade: T::Boolean, formula_name: String).returns(T::Boolean) }
      def self.no_upgrade_with_args?(no_upgrade, formula_name)
        no_upgrade && Bundle.upgrade_formulae.exclude?(formula_name)
      end

      sig { params(formula: String, array: T::Array[String]).returns(T::Boolean) }
      def self.formula_in_array?(formula, array)
        return true if array.include?(formula)
        return true if array.include?(Utils.name_from_full_name(formula))

        old_name = formula_oldnames[formula]
        old_name ||= formula_oldnames[Utils.name_from_full_name(formula)]
        return true if old_name && array.include?(old_name)

        resolved_full_name = formula_aliases[formula]
        return false unless resolved_full_name
        return true if array.include?(resolved_full_name)
        return true if array.include?(Utils.name_from_full_name(resolved_full_name))

        false
      end

      sig { params(formula: String).returns(T::Boolean) }
      def self.formula_installed?(formula)
        # Fully qualified tap formulae can be checked by their Cellar rack name
        # without loading the formula from an untrusted tap.
        return installed_formulae.include?(Utils.name_from_full_name(formula)) if Utils.full_name?(formula)

        formula_in_array?(formula, installed_formulae)
      end

      sig { params(formula: String).returns(T::Boolean) }
      def self.formula_tap_changed?(formula)
        return false unless Utils.full_name?(formula)

        require "formulary"
        return false unless (name_tap_type = Formulary.tap_formula_name_type(formula, warn: false))

        name, tap, = name_tap_type
        return false unless (keg = Keg.from_rack(HOMEBREW_CELLAR/name))

        keg.tab.tap != tap
      end

      sig { params(formula: String).returns(T::Boolean) }
      def self.formula_upgradable?(formula)
        return false unless formula_installed?(formula)

        # Reading the formula is needed for authoritative outdated state, so
        # report trust problems before the upgrade check tries to load it.
        if Utils.full_name?(formula) && Homebrew::EnvConfig.require_tap_trust?
          require "trust"

          unless Homebrew::Trust.trusted?(:formula, formula)
            opoo "Cannot check whether #{formula} is outdated because its tap is not trusted. " \
                 "Run `brew trust --formula #{formula}` to trust it."
            return true
          end
        end

        # Check local cache first and then authoritative Homebrew source.
        (formula_in_array?(formula, upgradable_formulae) && Formula[formula].outdated?) || false
      end

      sig { override.params(formula: Object, no_upgrade: T::Boolean).returns(T::Boolean) }
      def installed_and_up_to_date?(formula, no_upgrade: false)
        name = formula_name(formula)
        return false unless self.class.formula_installed_and_up_to_date?(name, no_upgrade:)

        options = formula_options(formula)
        link_status = self.class.link_status_to_check(name, options)
        return true if link_status.nil?

        self.class.installed_formula(name).linked? == link_status
      end
    end
  end
end
