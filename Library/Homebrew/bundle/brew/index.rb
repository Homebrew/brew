# typed: strict
# frozen_string_literal: true

module Homebrew
  module Bundle
    class Brew
      sig { returns(T::Array[String]) }
      def self.installed_formulae
        @installed_formulae ||= Formula.installed_formula_names
      end

      sig { returns(T::Array[String]) }
      def self.upgradable_formulae
        outdated_formulae - pinned_formulae
      end

      sig { returns(T::Array[String]) }
      def self.outdated_formulae
        @outdated_formulae ||= formulae.filter_map { |f| f[:name] if f[:outdated?] }
      end

      sig { returns(T::Array[String]) }
      def self.pinned_formulae
        @pinned_formulae ||= formulae.filter_map { |f| f[:name] if f[:pinned?] }
      end

      sig { params(formula: String).returns(T::Boolean) }
      def self.formula_pinned?(formula)
        formula_in_array?(formula, pinned_formulae)
      end

      sig { params(name: String).returns(T.nilable(T::Hash[Symbol, T.untyped])) }
      def self.find_formula(name)
        formula = T.cast(formulae_by_full_name(name), T.nilable(T::Hash[Symbol, T.untyped]))
        formula.presence || formulae_by_name(name)
      end

      sig { returns(T::Array[T::Hash[Symbol, T.untyped]]) }
      def self.formulae
        return @formulae if @formulae

        formulae_by_full_name
        # formulae_by_full_name sets @formulae as a side effect of calling sort!
        T.cast(@formulae, T::Array[T::Hash[Symbol, T.untyped]])
      end

      # Returns formula names and all declared dependencies, including optional dependencies.
      sig { params(formulae: T::Array[Formula]).returns(T::Array[String]) }
      def self.formula_names_with_dependencies(formulae)
        formulae.flat_map do |formula|
          formula.recursive_dependencies { nil }.map(&:name).prepend(formula.full_name)
        end.uniq
      end

      # Returns the full `@formulae_by_full_name` map when called without a name,
      # or a single formula's attribute hash when called with a name.
      sig {
        params(name: T.nilable(String)).returns(
          T.nilable(T.any(T::Hash[Symbol, T.untyped], T::Hash[String, T::Hash[Symbol, T.untyped]])),
        )
      }
      def self.formulae_by_full_name(name = nil)
        return @formulae_by_full_name[name] if name.present? && @formulae_by_full_name&.key?(name)

        require "formula"
        require "formulary"
        Formulary.enable_factory_cache!

        @formulae_by_name ||= {}
        @formulae_by_full_name ||= {}

        if name.nil?
          formulae = Formula.installed.map { add_formula(it) }
          sort!(formulae)
          return @formulae_by_full_name
        end

        formula = Formula[name]
        add_formula(formula)
      rescue FormulaUnavailableError => e
        opoo "'#{name}' formula is unreadable: #{e}"
        {}
      end

      sig { params(name: String).returns(T.nilable(T::Hash[Symbol, T.untyped])) }
      def self.formulae_by_name(name)
        T.cast(formulae_by_full_name(name), T.nilable(T::Hash[Symbol, T.untyped])) || @formulae_by_name&.[](name)
      end

      sig { returns(T::Hash[String, String]) }
      def self.formula_aliases
        return @formula_aliases if @formula_aliases

        @formula_aliases = {}
        formulae.each do |f|
          aliases = f[:aliases]
          next if aliases.blank?

          aliases.each do |a|
            @formula_aliases[a] = f[:full_name]
            if (tap_name = Utils.tap_from_full_name(f[:full_name]))
              @formula_aliases["#{tap_name}/#{a}"] = f[:full_name]
            end
          end
        end
        @formula_aliases
      end

      sig { returns(T::Hash[String, String]) }
      def self.formula_oldnames
        return @formula_oldnames if @formula_oldnames

        @formula_oldnames = {}
        formulae.each do |f|
          oldnames = f[:oldnames]
          next if oldnames.blank?

          oldnames.each do |oldname|
            @formula_oldnames[oldname] = f[:full_name]
            if (tap_name = Utils.tap_from_full_name(f[:full_name]))
              @formula_oldnames["#{tap_name}/#{oldname}"] = f[:full_name]
            end
          end
        end
        @formula_oldnames
      end
    end
  end
end
