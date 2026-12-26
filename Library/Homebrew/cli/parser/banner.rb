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

          options = if @non_global_processed_options.empty?
            ""
          elsif @non_global_processed_options.count > 2
            " [<options>]"
          else
            required_argument_types = [:required_flag, :comma_array]
            @non_global_processed_options.map do |option, type|
              next " [`#{option}=`]" if required_argument_types.include? type

              " [`#{option}`]"
            end.join
          end

          named_args = ""
          if @named_args_type.present? && @named_args_type != :none
            arg_type = if @named_args_type.is_a? Array
              types = @named_args_type.filter_map do |type|
                next unless type.is_a? Symbol
                next SYMBOL_TO_USAGE_MAPPING[type] if SYMBOL_TO_USAGE_MAPPING.key?(type)

                "<#{type}>"
              end
              types << "<subcommand>" if @named_args_type.any?(String)
              types.join("|")
            elsif SYMBOL_TO_USAGE_MAPPING.key? @named_args_type
              SYMBOL_TO_USAGE_MAPPING[@named_args_type]
            else
              "<#{@named_args_type}>"
            end

            named_args = if @min_named_args.nil? && @max_named_args == 1
              " [#{arg_type}]"
            elsif @min_named_args.nil?
              " [#{arg_type} ...]"
            elsif @min_named_args == 1 && @max_named_args == 1
              " #{arg_type}"
            elsif @min_named_args == 1
              " #{arg_type} [...]"
            else
              " #{arg_type} ..."
            end
          end

          "#{command_names.join(", ")}#{options}#{named_args}"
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
