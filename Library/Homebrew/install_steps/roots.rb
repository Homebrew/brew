# typed: strict
# frozen_string_literal: true

module Homebrew
  module InstallSteps
    class Runner
      private

      sig { params(base: String, formula: T.nilable(String)).returns(Pathname) }
      def root_path(base, formula)
        case base
        when "home"
          context_value(:home) ? context_path(base) : Pathname(Dir.home)
        when "temp"
          context_value(:temp) ? context_path(base) : HOMEBREW_TEMP
        when "homebrew_prefix"
          HOMEBREW_PREFIX
        when "formula_pkgetc"
          formula_base(formula, :pkgetc)
        when "formula_opt_prefix"
          formula_base(formula, :opt_prefix)
        else
          context_path(base)
        end
      end

      sig { params(base: String).returns(Pathname) }
      def context_path(base)
        method = base.to_sym
        value = context_value(method) || begin
          config = context_value(:config)
          config.public_send(method) if config.respond_to?(method)
        end
        raise ArgumentError, "unknown install step base: #{base}" if value.nil?

        Pathname(value.to_s)
      end

      sig { params(formula: T.nilable(String), method: Symbol).returns(Pathname) }
      def formula_base(formula, method)
        raise ArgumentError, "missing formula for install step base" if formula.blank?

        case method
        when :pkgetc
          HOMEBREW_PREFIX/"etc"/Utils.name_from_full_name(formula)
        when :opt_prefix
          Utils::Path.formula_opt_prefix(formula)
        else
          # Unreachable: `root_path` only passes the methods handled above.
          # simplecov:disable
          raise ArgumentError, "unknown formula install step base: #{method}"
          # simplecov:enable
        end
      end

      sig { params(method: Symbol).returns(T.nilable(Object)) }
      def context_value(method)
        @context.public_send(method) if @context.respond_to?(method)
      end
    end
  end
end
