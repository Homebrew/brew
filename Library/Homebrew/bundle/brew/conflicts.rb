# typed: strict
# frozen_string_literal: true

module Homebrew
  module Bundle
    class Brew
      private

      sig { params(formula: Object).returns(String) }
      def formula_name(formula)
        return formula.name if formula.is_a?(Dsl::Entry)
        return formula if formula.is_a?(String)

        raise "formula must be a String or Dsl::Entry, got #{formula.class}: #{formula}"
      end

      sig { params(formula: Object).returns(Homebrew::Bundle::EntryOptions) }
      def formula_options(formula)
        return formula.options if formula.is_a?(Dsl::Entry)

        {}
      end

      sig { returns(T::Boolean) }
      def installed?
        self.class.formula_installed?(@name)
      end

      sig { returns(T::Boolean) }
      def linked?
        self.class.installed_formula(@full_name).linked?
      end

      sig { returns(T::Boolean) }
      def keg_only?
        self.class.installed_formula(@full_name).keg_only?
      end

      sig { returns(T::Array[String]) }
      def conflicts_with
        @conflicts_with ||= begin
          conflicts_with = Set.new
          conflicts_with += @conflicts_with_arg

          if (formula = T.cast(self.class.formulae_by_full_name(@full_name),
                               T.nilable(T::Hash[Symbol, T.untyped]))) &&
             (formula_conflicts_with = formula[:conflicts_with])
            conflicts_with += formula_conflicts_with
          end

          conflicts_with.to_a
        end
      end

      sig { params(verbose: T::Boolean).returns(T::Boolean) }
      def resolve_conflicts!(verbose:)
        conflicts_with.each do |conflict|
          next unless self.class.formula_installed?(conflict)

          if verbose
            puts <<~EOS
              Unlinking #{conflict} formula.
              It is currently installed and conflicts with #{@name}.
            EOS
          end
          return false unless Bundle.brew("unlink", conflict, verbose:)

          next unless restart_service?

          require "bundle/brew_services"
          puts "Stopping #{conflict} service (if it is running)." if verbose
          Services.stop(conflict, verbose:)
        end

        true
      end
    end
  end
end
