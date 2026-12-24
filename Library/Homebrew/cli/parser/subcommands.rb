# typed: strict
# frozen_string_literal: true

module Homebrew
  module CLI
    class Parser
      sig { void }
      def hide_from_man_page!
        if @current_subcommands.present?
          @current_subcommands.each do |subcommand_name|
            subcommand = subcommand_for_name(subcommand_name)
            raise ArgumentError, "unknown subcommand: #{subcommand_name}" if subcommand.nil?

            subcommand.hidden = true
          end
          return
        end

        @hide_from_man_page = true
      end

      sig {
        params(
          name:          String,
          aliases:       T::Array[String],
          alias_options: T::Hash[String, String],
          description:   T.nilable(String),
          default:       T::Boolean,
          hidden:        T::Boolean,
          replacement:   T.nilable(T.any(String, Symbol)),
          odeprecated:   T::Boolean,
          odisabled:     T::Boolean,
          block:         T.nilable(T.proc.bind(Parser).void),
        ).void
      }
      def subcommand(name, aliases: [], alias_options: {}, description: nil, default: false, hidden: false,
                     replacement: nil, odeprecated: false, odisabled: false, &block)
        previous_subcommands = @current_subcommands
        hidden = true if odeprecated || odisabled

        @subcommands << Subcommand.new(
          name:,
          aliases:       aliases | alias_options.keys,
          alias_options:,
          description:,
          default:,
          hidden:,
          replacement:,
          odeprecated:,
          odisabled:,
        )

        @current_subcommands = [name]
        instance_eval(&block) if block
      ensure
        @current_subcommands = previous_subcommands
      end

      sig { returns(T::Array[String]) }
      def subcommand_names = @subcommands.map(&:name)

      sig { returns(T.nilable(Subcommand)) }
      def default_subcommand = @subcommands.find(&:default)

      sig { params(name: String).returns(T.nilable(Subcommand)) }
      def subcommand_for_name(name)
        @subcommands.find { |subcommand| subcommand.name == name || subcommand.aliases.include?(name) }
      end

      sig { params(subcommand_name: T.nilable(String)).returns(Args::OptionsType) }
      def processed_options_for_subcommand(subcommand_name)
        subcommand = if subcommand_name
          subcommand_for_name(subcommand_name)
        else
          default_subcommand
        end
        canonical_subcommand = subcommand&.name

        root_options = @processed_options_by_subcommand.fetch(nil, [])
        return root_options if canonical_subcommand.nil?

        root_options + @processed_options_by_subcommand.fetch(canonical_subcommand, [])
      end

      sig { returns(Args::OptionsType) }
      def processed_options_for_root_command
        @processed_options_by_subcommand.fetch(nil, [])
      end

      sig { params(subcommand_name: String).returns(ArgType) }
      def named_args_type_for_subcommand(subcommand_name)
        subcommand_for_name(subcommand_name)&.named_args_type
      end

      sig { params(named_args: T::Array[String]).returns(T.nilable(String)) }
      def subcommand_name(named_args)
        subcommand = if named_args.empty?
          default_subcommand
        else
          subcommand_for_name(named_args.fetch(0))
        end

        subcommand&.name
      end

      sig { params(option: String).returns(T::Array[String]) }
      def subcommands_for_option(option)
        @option_subcommands.fetch(option_to_name(option), [])
      end

      private

      sig { params(option: String, subcommand_name: T.nilable(String)).returns(T::Boolean) }
      def option_allowed_for_subcommand?(option, subcommand_name)
        subcommands = @option_subcommands[option]
        return true if subcommands.blank?

        subcommand_name.present? && subcommands.include?(subcommand_name)
      end

      sig { params(subcommands: T.nilable(T.any(String, T::Array[String]))).returns(T.nilable(T::Array[String])) }
      def effective_subcommands(subcommands)
        return @current_subcommands if subcommands.nil?

        Array(subcommands).map do |subcommand|
          subcommand_for_name(subcommand)&.name || subcommand
        end
      end
    end
  end
end
