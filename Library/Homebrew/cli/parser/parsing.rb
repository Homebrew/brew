# typed: strict
# frozen_string_literal: true

module Homebrew
  module CLI
    class Parser
      sig { params(argv: T::Array[String], ignore_invalid_options: T::Boolean, formula: T.nilable(Formula)).returns(Args) }
      def parse(argv = ARGV.freeze, ignore_invalid_options: false, formula: nil)
        raise "Arguments were already parsed!" if @args_parsed

        # Parse the built-in options first to find the formulae supplying additional options.
        if @formula_options
          remaining, non_options = parse_remaining(argv, ignore_invalid_options: true)
          argv = [*remaining, "--", *non_options]
          unless option_passed?("cask")
            option_formulae = if formula
              [[formula.name, formula.options]]
            else
              options_by_formula(argv, help: ignore_invalid_options || args.help?)
            end
            add_formula_options(option_formulae)
          end
        end

        remaining, non_options = parse_remaining(argv, ignore_invalid_options:)

        named_args = []
        unless ignore_invalid_options
          named_args = remaining + non_options
          if (subcommand_arg = named_args.first) && (subcommand = subcommand_for_name(subcommand_arg))
            alias_option = subcommand.alias_options[subcommand_arg]
            set_switch([alias_option], value: true, from: :args) if alias_option
          end
          unless @is_dev_cmd
            set_default_options
            validate_options
          end
          check_constraints(named_args)
          check_named_args_count(named_args, @named_args_type, @min_named_args, @max_named_args)
          check_subcommand_violations(named_args)
        end

        finalise_args(named_args, remaining, non_options, ignore_invalid_options:)
      end

      private

      sig {
        params(named_args: T::Array[String], remaining: T::Array[String], non_options: T::Array[String],
               ignore_invalid_options: T::Boolean)
          .returns(Args)
      }
      def finalise_args(named_args, remaining, non_options, ignore_invalid_options:)
        named_args = parse_subcommand(named_args) if @subcommands.present?
        remaining_args = non_options.empty? ? remaining : [*remaining, "--", *non_options]
        @args.freeze_remaining_args!(remaining_args)
        @args.freeze_processed_options!(
          @processed_options,
          env_options: @switch_sources.filter_map { |name, source| name if source == :env },
        )
        # NamedArgs captures the selected build flags when it is created.
        @args.freeze_named_args!(named_args, cask_options: @cask_options, without_api: @named_args_without_api)
        @args.freeze

        @args_parsed = T.let(true, T.nilable(TrueClass))

        if !ignore_invalid_options && @args.help?
          puts generate_help_text(remaining_args: @subcommands.present? ? remaining : nil)
          exit
        end

        @args
      end

      sig { params(option_formulae: T::Array[[String, Options]]).void }
      def add_formula_options(option_formulae)
        option_formulae.each do |formula_name, options|
          options.each do |o|
            name = o.flag
            description = "`#{formula_name}`: #{o.description}"
            if name.end_with? "="
              flag(name, description:)
            else
              switch name, description:
            end

            conflicts "--cask", name
          end
        end
      end

      sig { params(named_args: T::Array[String]).returns(T::Array[String]) }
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

      sig { params(named_args: T::Array[String]).void }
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
