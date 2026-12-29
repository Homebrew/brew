# typed: strict
# frozen_string_literal: true

module Homebrew
  module CLI
    class Parser
      T::Sig::WithoutRuntime.sig { params(argv: T::Array[String], ignore_invalid_options: T::Boolean, formula: T.nilable(Formula)).returns(Args) }
      def parse(argv = ARGV.freeze, ignore_invalid_options: false, formula: nil)
        raise "Arguments were already parsed!" if @args_parsed

        # Parse the built-in options first to find the formulae supplying additional options.
        if @formula_options
          remaining, non_options = parse_remaining(argv, ignore_invalid_options: true)
          argv = [*remaining, "--", *non_options]
        end

        if @formula_options && !option_passed?("cask")
          option_formulae = if formula
            [formula]
          else
            formulae(argv, help: ignore_invalid_options || args.help?)
          end
          add_formula_options(option_formulae)
        end

        remaining, non_options = parse_remaining(argv, ignore_invalid_options:)

        named_args = if ignore_invalid_options
          []
        else
          remaining + non_options
        end

        unless ignore_invalid_options
          if @subcommands.present? && named_args.present?
            subcommand_arg = named_args.fetch(0)
            if (subcommand = subcommand_for_name(subcommand_arg)) && subcommand.alias_options.key?(subcommand_arg)
              set_switch([subcommand.alias_options.fetch(subcommand_arg)], value: true, from: :args)
            end
          end
          unless @is_dev_cmd
            set_default_options
            validate_options
          end
          check_constraints(named_args)
          check_named_args_count(named_args, @named_args_type, @min_named_args, @max_named_args)
          check_subcommand_violations(named_args)
        end

        named_args = parse_subcommand(named_args) if @subcommands.present?
        @args.freeze_named_args!(named_args, cask_options: @cask_options, without_api: @named_args_without_api)
        remaining_args = if non_options.empty?
          remaining
        else
          [*remaining, "--", *non_options]
        end
        @args.freeze_remaining_args!(remaining_args)
        @args.freeze_processed_options!(
          @processed_options,
          env_options: @switch_sources.filter_map { |name, source| name if source == :env },
        )
        @args.freeze

        @args_parsed = T.let(true, T.nilable(TrueClass))

        if !ignore_invalid_options && @args.help?
          puts generate_help_text(remaining_args: @subcommands.present? ? remaining : nil)
          exit
        end

        @args
      end

      private

      T::Sig::WithoutRuntime.sig { params(option_formulae: T::Array[Formula]).void }
      def add_formula_options(option_formulae)
        option_formulae.each do |f|
          f.options.each do |o|
            name = o.flag
            description = "`#{f.name}`: #{o.description}"
            if name.end_with? "="
              flag(name, description:)
            else
              switch name, description:
            end

            conflicts "--cask", name
          end
        end
      end

      T::Sig::WithoutRuntime.sig { params(named_args: T::Array[String]).returns(T::Array[String]) }
      def parse_subcommand(named_args)
        parsed_subcommand = subcommand_name(named_args)
        # This odeprecated should stick around indefinitely.
        if parsed_subcommand && (subcommand = subcommand_for_name(parsed_subcommand)) &&
           (subcommand.odeprecated || subcommand.odisabled)
          odeprecated "the `#{subcommand.name}` subcommand", subcommand.replacement,
                      disable: subcommand.odisabled
        end
        set_args_method(:subcommand, parsed_subcommand)
        return [] unless parsed_subcommand

        named_args.drop(1)
      end

      T::Sig::WithoutRuntime.sig { params(named_args: T::Array[String]).void }
      def check_constraints(named_args)
        @conflicts.each do |mutually_exclusive_options_group|
          @constraints.each do |p, s, _subcommands|
            next unless Set[p, s].subset?(mutually_exclusive_options_group.to_set)

            raise InvalidConstraintError.new(p, s)
          end
        end
        check_conflicts
        constraint_subcommand = subcommand_name(named_args)
        @constraints.each do |primary, secondary, subcommands|
          next if subcommands.present? &&
                  (constraint_subcommand.nil? || subcommands.exclude?(constraint_subcommand))

          primary_passed = option_passed?(primary)
          secondary_passed = option_passed?(secondary)

          next if !secondary_passed || primary_passed

          primary = name_to_option(primary)
          secondary = name_to_option(secondary)

          raise OptionConstraintError.new(primary, secondary, missing: true)
        end
      end
    end
  end
end
