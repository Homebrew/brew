# typed: strict
# frozen_string_literal: true

module Homebrew
  module CLI
    class Parser
      private

      sig { returns(String) }
      def generate_banner
        @usage_banner ||= begin
          command_names = ["`#{@command_name}`"]
          aliases_to_skip = %w[instal uninstal]
          command_names += Commands::HOMEBREW_INTERNAL_COMMAND_ALIASES.filter_map do |command_alias, command|
            next if aliases_to_skip.include? command_alias

            "`#{command_alias}`" if command == @command_name
          end.sort

          "#{command_names.join(", ")}#{options_usage}#{named_args_usage}"
        end

        description_parts = T.let([], T::Array[String])
        description_parts << @description if @description.present?
        @subcommands.each do |subcommand|
          next if subcommand.hidden

          usage_banner = subcommand.usage_banner
          description_parts << usage_banner if usage_banner.present?
        end

        @parser.banner = <<~BANNER
          #{@usage_banner}

          #{description_parts.join("\n\n")}

        BANNER
      end

      sig { returns(String) }
      def options_usage
        return " [<options>]" if @non_global_processed_options.count > 2

        @non_global_processed_options.map do |option, type|
          next " [`#{option}=`]" if [:required_flag, :comma_array].include?(type)

          " [`#{option}`]"
        end.join
      end

      sig { returns(String) }
      def named_args_usage
        return "" if @named_args_type.blank? || @named_args_type == :none

        types = Array(@named_args_type)
        names = types.grep(Symbol).map { |type| SYMBOL_TO_USAGE_MAPPING.fetch(type) { "<#{type}>" } }
        names << "<subcommand>" if types.any?(String)
        arg_type = names.join("|")

        single = @max_named_args == 1
        case @min_named_args
        when nil
          single ? " [#{arg_type}]" : " [#{arg_type} ...]"
        when 1
          single ? " #{arg_type}" : " #{arg_type} [...]"
        else
          " #{arg_type} ..."
        end
      end

      sig { params(desc: String).returns(T::Array[String]) }
      def wrap_option_desc(desc)
        Formatter.format_help_text(desc, width: Formatter::OPTION_DESC_WIDTH).split("\n")
      end

      sig { params(subcommand_name: T.nilable(String)).returns(String) }
      def option_summaries_text(subcommand_name)
        lines = T.let([], T::Array[String])
        short_options = T.let({}, T::Hash[String, T::Boolean])
        long_options = T.let({}, T::Hash[String, T::Boolean])

        processed_option_summaries = @processed_option_summaries_by_subcommand.fetch(nil, [])
        if subcommand_name.present?
          processed_option_summaries += @processed_option_summaries_by_subcommand.fetch(subcommand_name, [])
        end

        processed_option_summaries.each do |option, hidden|
          next if hidden

          option.summarize(short_options, long_options, @parser.summary_width, @parser.summary_width - 1,
                           @parser.summary_indent) { |line| lines << line }
        end

        lines.join("\n")
      end
    end
  end
end
