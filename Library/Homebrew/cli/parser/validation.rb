# typed: strict
# frozen_string_literal: true

module Homebrew
  module CLI
    class Parser
      private

      sig { params(name: String).returns(T::Boolean) }
      def option_passed?(name)
        [name.to_sym, :"#{name}?"].any? do |method|
          @args.public_send(method) if @args.respond_to?(method)
        end
      end

      sig {
        params(name: String, depends_on: T.nilable(String),
               subcommands: T.nilable(T.any(String, T::Array[String]))).void
      }
      def set_constraints(name, depends_on:, subcommands:)
        return if depends_on.nil?

        primary = option_to_name(depends_on)
        secondary = option_to_name(name)
        @constraints << [primary, secondary, effective_subcommands(subcommands)]
      end

      sig { void }
      def check_conflicts
        @conflicts.each do |mutually_exclusive_options_group|
          violations = mutually_exclusive_options_group.select do |option|
            option_passed? option
          end

          next if violations.count < 2

          env_var_options = violations.select do |option|
            @switch_sources[option_to_name(option)] == :env
          end

          select_cli_arg = violations.count - env_var_options.count == 1
          raise OptionConflictError, violations.map { name_to_option(it) } unless select_cli_arg

          disable_switch(env_var_options)
        end
      end

      sig { params(args: T::Array[String], type: ArgType, min: T.nilable(Integer), max: T.nilable(Integer)).void }
      def check_named_args_count(args, type, min, max)
        types = Array(type).filter_map do |type|
          next type if type.is_a? Symbol

          :subcommand
        end.uniq

        exception = if min && max && min == max && args.size != max
          NumberOfNamedArgumentsError.new(min, types:)
        elsif min && args.size < min
          MinNamedArgumentsError.new(min, types:)
        elsif max && args.size > max
          MaxNamedArgumentsError.new(max, types:)
        end

        raise exception if exception
      end

      sig { params(args: T::Array[String]).void }
      def check_subcommand_violations(args)
        return if @subcommands.empty?

        subcommand = if args.empty?
          default_subcommand
        else
          subcommand_for_name(args.fetch(0))
        end
        raise UsageError, "unknown subcommand: `#{args.first}`" if subcommand.nil? && args.present?
        return if subcommand.nil?

        subcommand_args = if args.empty?
          args
        else
          args.drop(1)
        end
        check_named_args_count(subcommand_args, subcommand.named_args_type, subcommand.min_named_args,
                               subcommand.max_named_args)
        @option_sources.each do |option, source|
          next if source == :env
          next if option_allowed_for_subcommand?(option, subcommand.name)

          option_type = @option_types.fetch(option)
          option_type_name = if option_type == :switch
            "switch"
          else
            "flag"
          end
          raise UsageError, "The `#{subcommand.name}` subcommand does not accept the `#{name_to_option(option)}` " \
                            "#{option_type_name}."
        end
      end
    end
  end
end
